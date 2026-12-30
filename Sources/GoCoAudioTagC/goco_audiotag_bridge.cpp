// SPDX-License-Identifier: Apache-2.0
// Pure C ABI bridge over TagLib + Lyrico's tag engine.
// Adapted from Replica0110/Lyrico (taglib.cpp, jni_metadata.cpp).

#include "goco_audiotag.h"
#include "audio_file.h"
#include "tag_writer.h"

#include <apefile.h>
#include <asftag.h>
#include <fcntl.h>
#include <id3v1genres.h>
#include <id3v2framefactory.h>
#include <id3v2tag.h>
#include <infotag.h>
#include <mp4file.h>
#include <textidentificationframe.h>
#include <tiostream.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <vector>

namespace {

constexpr size_t kCopyBufferSize = 64 * 1024;
constexpr TagLib::offset_t kMaxOffset = std::numeric_limits<TagLib::offset_t>::max();
constexpr TagLib::offset_t kMinOffset = std::numeric_limits<TagLib::offset_t>::min();

// Pre-warm all four unsynchronized function-local lazy statics inside vendored TagLib
// before concurrent reads/writes can race on their initialization.
void warmTagLibStaticsOnce() {
    static std::once_flag once;
    std::call_once(once, []() {
        // 1. TextIdentificationFrame::involvedPeopleMap() (textidentificationframe.cpp:163)
        (void)TagLib::ID3v2::TextIdentificationFrame::involvedPeopleMap();

        // 2. ASF::Tag::setProperties -> reverseKeyMap (asftag.cpp:344)
        TagLib::ASF::Tag asfTag;
        (void)asfTag.setProperties(TagLib::PropertyMap());

        // 3. RIFF::Info::Tag::setProperties -> idForPropertyKey (infotag.cpp:221)
        TagLib::RIFF::Info::Tag infoTag;
        (void)infoTag.setProperties(TagLib::PropertyMap());

        // 4. ID3v2::FrameFactory::rebuildAggregateFrames -> tiplKeys (id3v2framefactory.cpp:373)
        TagLib::ID3v2::Tag id3v2Tag;
        id3v2Tag.header()->setMajorVersion(3);
        auto *tipl = new TagLib::ID3v2::TextIdentificationFrame("TIPL");
        TagLib::StringList values;
        values.append("PRODUCER");
        values.append("Init");
        tipl->setText(values);
        id3v2Tag.addFrame(tipl);
        TagLib::ID3v2::FrameFactory::instance()->rebuildAggregateFrames(&id3v2Tag);
    });
}

bool addOffsetChecked(TagLib::offset_t base, TagLib::offset_t delta, TagLib::offset_t &out) {
    if (delta > 0 && base > kMaxOffset - delta) return false;
    if (delta < 0 && base < kMinOffset - delta) return false;
    out = base + delta;
    return true;
}

class CheckedFdIOStream final : public TagLib::IOStream {
public:
    CheckedFdIOStream(int fd, bool readOnly) : fd_(fd), readOnly_(readOnly) {}

    ~CheckedFdIOStream() override {
        if (fd_ >= 0) {
            ::close(fd_);
            fd_ = -1;
        }
    }

    TagLib::FileName name() const override {
        return "";
    }

    TagLib::ByteVector readBlock(size_t length) override {
        if (!isOpen() || length == 0 || pos_ < 0) return TagLib::ByteVector();
        const TagLib::offset_t fileLen = lengthChecked(!readOnly_);
        if (fileLen < 0 || pos_ >= fileLen) return TagLib::ByteVector();
        const auto remaining = static_cast<uint64_t>(fileLen - pos_);
        const auto clamped = static_cast<size_t>(std::min<uint64_t>(
            std::min<uint64_t>(length, remaining),
            std::numeric_limits<unsigned int>::max()));
        if (clamped == 0) return TagLib::ByteVector();

        TagLib::ByteVector buffer(static_cast<unsigned int>(clamped));
        const ssize_t n = preadSome(pos_, buffer.data(), clamped, !readOnly_);
        if (n <= 0) return TagLib::ByteVector();
        buffer.resize(static_cast<unsigned int>(n));
        pos_ += static_cast<TagLib::offset_t>(n);
        return buffer;
    }

    void writeBlock(const TagLib::ByteVector &data) override {
        if (!isOpen() || readOnly_ || writeError_) {
            writeError_ = true;
            return;
        }
        if (data.isEmpty()) return;
        if (!pwriteAll(pos_, data.data(), data.size())) return;
        pos_ += static_cast<TagLib::offset_t>(data.size());
    }

    void insert(const TagLib::ByteVector &data,
                TagLib::offset_t start = 0,
                size_t replace = 0) override {
        if (!isOpen() || readOnly_ || writeError_ || start < 0) {
            writeError_ = true;
            return;
        }
        const TagLib::offset_t fileLen = lengthChecked(true);
        if (fileLen < 0) return;

        const size_t dataSize = data.size();
        if (start > fileLen) {
            if (dataSize > 0 && !pwriteAll(start, data.data(), dataSize)) return;
            TagLib::offset_t nextPos = start;
            if (static_cast<uint64_t>(dataSize) <= static_cast<uint64_t>(kMaxOffset - start)) {
                nextPos = start + static_cast<TagLib::offset_t>(dataSize);
            }
            pos_ = nextPos;
            return;
        }

        const auto available = static_cast<uint64_t>(fileLen - start);
        const auto effectiveReplace = static_cast<size_t>(std::min<uint64_t>(replace, available));
        if (dataSize == effectiveReplace) {
            if (dataSize > 0 && !pwriteAll(start, data.data(), dataSize)) return;
            pos_ = start + static_cast<TagLib::offset_t>(dataSize);
            return;
        }
        if (dataSize < effectiveReplace) {
            if (dataSize > 0 && !pwriteAll(start, data.data(), dataSize)) return;
            const TagLib::offset_t afterInserted = start + static_cast<TagLib::offset_t>(dataSize);
            removeBlock(afterInserted, effectiveReplace - dataSize);
            if (!writeError_) pos_ = afterInserted;
            return;
        }

        const uint64_t deltaU64 = static_cast<uint64_t>(dataSize - effectiveReplace);
        if (deltaU64 > static_cast<uint64_t>(kMaxOffset - fileLen)) {
            writeError_ = true;
            return;
        }
        const auto delta = static_cast<TagLib::offset_t>(deltaU64);
        const TagLib::offset_t tailStart = start + static_cast<TagLib::offset_t>(effectiveReplace);
        TagLib::offset_t tailRemaining = fileLen - tailStart;

        if (tailRemaining > 0) {
            std::vector<char> buffer(kCopyBufferSize);
            while (tailRemaining > 0) {
                const auto chunk = static_cast<size_t>(
                    std::min<TagLib::offset_t>(tailRemaining, static_cast<TagLib::offset_t>(buffer.size())));
                const TagLib::offset_t readPos = tailStart + (tailRemaining - static_cast<TagLib::offset_t>(chunk));
                const TagLib::offset_t writePos = readPos + delta;
                const ssize_t n = preadSome(readPos, buffer.data(), chunk, true);
                if (n != static_cast<ssize_t>(chunk)) {
                    writeError_ = true;
                    return;
                }
                if (!pwriteAll(writePos, buffer.data(), chunk)) return;
                tailRemaining -= static_cast<TagLib::offset_t>(chunk);
            }
        }

        if (!pwriteAll(start, data.data(), dataSize)) return;
        pos_ = start + static_cast<TagLib::offset_t>(dataSize);
    }

    void removeBlock(TagLib::offset_t start = 0, size_t length = 0) override {
        if (!isOpen() || readOnly_ || writeError_) {
            writeError_ = true;
            return;
        }
        if (length == 0) return;
        if (start < 0) {
            writeError_ = true;
            return;
        }
        const TagLib::offset_t fileLen = lengthChecked(true);
        if (fileLen < 0 || start >= fileLen) return;

        const auto available = static_cast<uint64_t>(fileLen - start);
        const auto effectiveLength = static_cast<size_t>(std::min<uint64_t>(length, available));
        TagLib::offset_t readPos = start + static_cast<TagLib::offset_t>(effectiveLength);
        TagLib::offset_t writePos = start;

        if (readPos < fileLen) {
            std::vector<char> buffer(kCopyBufferSize);
            while (readPos < fileLen) {
                const auto chunk = static_cast<size_t>(
                    std::min<TagLib::offset_t>(fileLen - readPos, static_cast<TagLib::offset_t>(buffer.size())));
                const ssize_t n = preadSome(readPos, buffer.data(), chunk, true);
                if (n != static_cast<ssize_t>(chunk)) {
                    writeError_ = true;
                    return;
                }
                if (!pwriteAll(writePos, buffer.data(), chunk)) return;
                readPos += static_cast<TagLib::offset_t>(chunk);
                writePos += static_cast<TagLib::offset_t>(chunk);
            }
        }

        if (!truncateChecked(writePos)) return;
        pos_ = writePos;
    }

    bool readOnly() const override {
        return readOnly_;
    }

    bool isOpen() const override {
        return fd_ >= 0;
    }

    void seek(TagLib::offset_t offset, Position p = Beginning) override {
        if (!isOpen()) return;
        TagLib::offset_t nextPos = 0;
        switch (p) {
        case Beginning:
            nextPos = offset;
            break;
        case Current:
            if (!addOffsetChecked(pos_, offset, nextPos)) return;
            break;
        case End: {
            const TagLib::offset_t fileLen = lengthChecked(!readOnly_);
            if (fileLen < 0 || !addOffsetChecked(fileLen, offset, nextPos)) return;
            break;
        }
        default:
            return;
        }
        if (nextPos < 0) return;
        pos_ = nextPos;
    }

    void clear() override {
        // Deliberately keep writeError_ sticky across TagLib EOF clear() calls.
    }

    TagLib::offset_t tell() const override {
        return pos_;
    }

    TagLib::offset_t length() override {
        const TagLib::offset_t fileLen = lengthChecked(!readOnly_);
        return fileLen < 0 ? 0 : fileLen;
    }

    void truncate(TagLib::offset_t length) override {
        (void)truncateChecked(length);
    }

    bool syncAndCheck() {
        if (!isOpen() || readOnly_ || writeError_) return false;
        while (::fsync(fd_) != 0) {
            if (errno == EINTR) continue;
            writeError_ = true;
            return false;
        }
        return true;
    }

private:
    TagLib::offset_t lengthChecked(bool recordError) {
        if (!isOpen()) {
            if (recordError) writeError_ = true;
            return -1;
        }
        const off_t end = ::lseek(fd_, 0, SEEK_END);
        if (end < 0) {
            if (recordError) writeError_ = true;
            return -1;
        }
        return static_cast<TagLib::offset_t>(end);
    }

    ssize_t preadSome(TagLib::offset_t offset, char *buffer, size_t maxBytes, bool recordError) {
        if (!isOpen() || offset < 0) {
            if (recordError) writeError_ = true;
            return -1;
        }
        size_t total = 0;
        while (total < maxBytes) {
            if (static_cast<uint64_t>(total) > static_cast<uint64_t>(kMaxOffset - offset)) {
                if (recordError) writeError_ = true;
                return -1;
            }
            const off_t currentOffset = static_cast<off_t>(offset) + static_cast<off_t>(total);
            const ssize_t n = ::pread(fd_, buffer + total, maxBytes - total, currentOffset);
            if (n > 0) {
                total += static_cast<size_t>(n);
                continue;
            }
            if (n == 0) break;
            if (errno == EINTR) continue;
            if (recordError) writeError_ = true;
            return -1;
        }
        return static_cast<ssize_t>(total);
    }

    bool pwriteAll(TagLib::offset_t offset, const char *data, size_t size) {
        if (!isOpen() || readOnly_ || writeError_ || offset < 0) {
            writeError_ = true;
            return false;
        }
        if (size == 0) return true;
        if (static_cast<uint64_t>(size) > static_cast<uint64_t>(kMaxOffset - offset)) {
            writeError_ = true;
            return false;
        }
        size_t written = 0;
        while (written < size) {
            const off_t currentOffset = static_cast<off_t>(offset) + static_cast<off_t>(written);
            const ssize_t n = ::pwrite(fd_, data + written, size - written, currentOffset);
            if (n > 0) {
                written += static_cast<size_t>(n);
                continue;
            }
            if (n < 0 && errno == EINTR) continue;
            writeError_ = true;
            return false;
        }
        return true;
    }

    bool truncateChecked(TagLib::offset_t newLength) {
        if (!isOpen() || readOnly_ || writeError_ || newLength < 0) {
            writeError_ = true;
            return false;
        }
        while (::ftruncate(fd_, static_cast<off_t>(newLength)) != 0) {
            if (errno == EINTR) continue;
            writeError_ = true;
            return false;
        }
        return true;
    }

    int fd_ = -1;
    bool readOnly_ = true;
    bool writeError_ = false;
    TagLib::offset_t pos_ = 0;
};

// Duplicates the borrowed fd so caller retains ownership of its descriptor.
std::unique_ptr<CheckedFdIOStream> openStream(int borrowed, bool writable) {
    if (borrowed < 0) return nullptr;
    const int fd = fcntl(borrowed, F_DUPFD_CLOEXEC, 0);
    if (fd < 0) return nullptr;
    const int flags = fcntl(fd, F_GETFL);
    if (flags < 0) {
        ::close(fd);
        return nullptr;
    }
    const bool fdIsReadOnly = (flags & O_ACCMODE) == O_RDONLY;
    if (writable && fdIsReadOnly) {
        ::close(fd);
        return nullptr;
    }
    try {
        auto stream = std::make_unique<CheckedFdIOStream>(fd, !writable || fdIsReadOnly);
        if (!stream->isOpen()) return nullptr;
        return stream;
    } catch (...) {
        ::close(fd);
        throw;
    }
}

char *dupCString(const std::string &value) {
    char *copy = static_cast<char *>(std::malloc(value.size() + 1));
    if (!copy) throw std::bad_alloc();
    if (!value.empty()) std::memcpy(copy, value.data(), value.size());
    copy[value.size()] = '\0';
    return copy;
}

char *dupTagString(const TagLib::String &value) {
    return dupCString(value.to8Bit(true));
}

uint8_t *dupBytes(const TagLib::ByteVector &bytes) {
    if (bytes.isEmpty()) return nullptr;
    auto *copy = static_cast<uint8_t *>(std::malloc(bytes.size()));
    if (!copy) throw std::bad_alloc();
    std::memcpy(copy, bytes.data(), bytes.size());
    return copy;
}

void freeMetadataInternal(GoCoTagMetadata *metadata) noexcept {
    if (!metadata) return;
    if (metadata->properties) {
        for (size_t i = 0; i < metadata->property_count; ++i) {
            auto &prop = metadata->properties[i];
            std::free(const_cast<char *>(prop.key));
            if (prop.values) {
                for (size_t j = 0; j < prop.value_count; ++j) {
                    std::free(const_cast<char *>(prop.values[j]));
                }
                std::free(const_cast<char **>(prop.values));
            }
        }
        std::free(metadata->properties);
    }
    if (metadata->pictures) {
        for (size_t i = 0; i < metadata->picture_count; ++i) {
            auto &pic = metadata->pictures[i];
            std::free(const_cast<uint8_t *>(pic.data));
            std::free(const_cast<char *>(pic.mime_type));
            std::free(const_cast<char *>(pic.description));
            std::free(const_cast<char *>(pic.picture_type));
        }
        std::free(metadata->pictures);
    }
    std::memset(metadata, 0, sizeof(*metadata));
}

} // namespace

extern "C" bool goco_tag_read_fd(int fd, bool read_pictures, GoCoTagMetadata *out_metadata) {
    if (!out_metadata) return false;
    std::memset(out_metadata, 0, sizeof(*out_metadata));

    GoCoTagMetadata result{};
    try {
        warmTagLibStaticsOnce();
        auto stream = openStream(fd, false);
        if (!stream) return false;
        auto file = lyrico::openAudioFile(stream.get(), true, false);
        if (!file) return false;

        const auto *audio = file->audioProperties();
        result.duration_ms = audio ? static_cast<int32_t>(audio->lengthInMilliseconds()) : 0;
        result.bitrate = audio ? static_cast<int32_t>(audio->bitrate()) : 0;
        result.sample_rate = audio ? static_cast<int32_t>(audio->sampleRate()) : 0;
        result.channels = audio ? static_cast<int32_t>(audio->channels()) : 0;
        result.rating = static_cast<int32_t>(lyrico::readRating(*file));
        result.picture_support = dynamic_cast<TagLib::MP4::File *>(file.get()) ? 0
                               : dynamic_cast<TagLib::APE::File *>(file.get()) ? 1 : 2;

        const auto properties = file->properties();
        if (!properties.isEmpty()) {
            result.properties = static_cast<GoCoTagProperty *>(
                std::calloc(properties.size(), sizeof(GoCoTagProperty)));
            if (!result.properties) throw std::bad_alloc();
            result.property_count = properties.size();

            size_t propIndex = 0;
            for (const auto &[key, values] : properties) {
                auto &dst = result.properties[propIndex++];
                dst.key = dupTagString(key);
                if (!values.isEmpty()) {
                    auto **arr = static_cast<const char **>(
                        std::calloc(values.size(), sizeof(const char *)));
                    if (!arr) throw std::bad_alloc();
                    dst.values = arr;
                    dst.value_count = values.size();
                    size_t valIndex = 0;
                    for (const auto &value : values) {
                        arr[valIndex++] = dupTagString(value);
                    }
                }
            }
        }

        if (read_pictures) {
            const auto pictures = lyrico::readPictures(*file);
            std::vector<TagLib::VariantMap> nonEmpty;
            nonEmpty.reserve(pictures.size());
            for (const auto &picture : pictures) {
                if (!picture.value("data").toByteVector().isEmpty()) {
                    nonEmpty.push_back(picture);
                }
            }
            if (!nonEmpty.empty()) {
                result.pictures = static_cast<GoCoTagPicture *>(
                    std::calloc(nonEmpty.size(), sizeof(GoCoTagPicture)));
                if (!result.pictures) throw std::bad_alloc();
                result.picture_count = nonEmpty.size();

                for (size_t i = 0; i < nonEmpty.size(); ++i) {
                    const auto &src = nonEmpty[i];
                    auto &dst = result.pictures[i];
                    const auto data = src.value("data").toByteVector();
                    dst.data = dupBytes(data);
                    dst.data_size = data.size();
                    dst.mime_type = dupTagString(src.value("mimeType").toString());
                    dst.description = dupTagString(src.value("description").toString());
                    dst.picture_type = dupTagString(src.value("pictureType").toString());
                }
            }
        }

        *out_metadata = result;
        return true;
    } catch (...) {
        freeMetadataInternal(&result);
        return false;
    }
}

extern "C" void goco_tag_free_metadata(GoCoTagMetadata *metadata) {
    freeMetadataInternal(metadata);
}

extern "C" bool goco_tag_write_fd(int fd,
                                  const GoCoTagUpdate *updates,
                                  size_t update_count,
                                  int32_t rating,
                                  const GoCoTagPictureInput *pictures,
                                  size_t picture_count,
                                  bool update_pictures) {
    try {
        if (update_count > 0 && !updates) return false;
        if (update_pictures && picture_count > 0 && !pictures) return false;

        warmTagLibStaticsOnce();
        auto stream = openStream(fd, true);
        if (!stream) return false;
        auto file = lyrico::openAudioFile(stream.get(), false, true);
        if (!file) return false;

        TagLib::PropertyMap propertyUpdates;
        for (size_t i = 0; i < update_count; ++i) {
            const auto &entry = updates[i];
            if (!entry.key) return false;
            const char *rawValue = entry.value ? entry.value : "";
            const TagLib::String key(entry.key, TagLib::String::UTF8);
            const TagLib::String value(rawValue, TagLib::String::UTF8);
            propertyUpdates[key] = TagLib::StringList(value);
        }

        bool saved = false;
        if (!update_pictures) {
            saved = lyrico::saveTags(*file, propertyUpdates, static_cast<int>(rating), nullptr);
        } else {
            TagLib::List<TagLib::VariantMap> pictureList;
            for (size_t i = 0; i < picture_count; ++i) {
                const auto &src = pictures[i];
                if (!src.data || src.data_size == 0 ||
                    src.data_size > std::numeric_limits<unsigned int>::max()) return false;
                TagLib::ByteVector bytes(reinterpret_cast<const char *>(src.data),
                                         static_cast<unsigned int>(src.data_size));
                TagLib::VariantMap item;
                item["data"] = bytes;
                item["mimeType"] = TagLib::String(src.mime_type ? src.mime_type : "", TagLib::String::UTF8);
                item["description"] = TagLib::String(src.description ? src.description : "", TagLib::String::UTF8);
                item["pictureType"] = TagLib::String(src.picture_type ? src.picture_type : "", TagLib::String::UTF8);
                pictureList.append(item);
            }
            saved = lyrico::saveTags(*file, propertyUpdates, static_cast<int>(rating), &pictureList);
        }
        return saved && stream->syncAndCheck();
    } catch (...) {
        return false;
    }
}

extern "C" const char *goco_tag_id3_genre_name(int32_t index) {
    if (index < 0) return nullptr;
    try {
        static const std::vector<std::string> genres = []() {
            const auto list = TagLib::ID3v1::genreList();
            std::vector<std::string> names;
            names.reserve(list.size());
            for (const auto &entry : list) {
                names.push_back(entry.to8Bit(true));
            }
            return names;
        }();
        const auto idx = static_cast<size_t>(index);
        if (idx >= genres.size()) return nullptr;
        return genres[idx].c_str();
    } catch (...) {
        return nullptr;
    }
}
