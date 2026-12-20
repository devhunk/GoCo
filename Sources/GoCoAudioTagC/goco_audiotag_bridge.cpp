// SPDX-License-Identifier: Apache-2.0
// Pure C ABI bridge over TagLib + Lyrico's tag engine.
// Adapted from Replica0110/Lyrico (taglib.cpp, jni_metadata.cpp).

#include "goco_audiotag.h"
#include "audio_file.h"
#include "tag_writer.h"

#include <apefile.h>
#include <fcntl.h>
#include <id3v1genres.h>
#include <mp4file.h>
#include <tfilestream.h>
#include <unistd.h>

#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <new>
#include <string>
#include <vector>

namespace {

// FileStream takes ownership only when fdopen succeeds. Caller owns the original fd.
std::unique_ptr<TagLib::FileStream> openStream(int borrowed, bool writable) {
    if (borrowed < 0) return nullptr;
    const int fd = fcntl(borrowed, F_DUPFD_CLOEXEC, 0);
    if (fd < 0) return nullptr;
    std::unique_ptr<TagLib::FileStream> stream;
    try {
        stream = std::make_unique<TagLib::FileStream>(fd, !writable);
    } catch (...) {
        close(fd);
        throw;
    }
    if (!stream->isOpen()) {
        close(fd);
        return nullptr;
    }
    if (writable && stream->readOnly()) return nullptr;
    return stream;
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

        if (!update_pictures) {
            return lyrico::saveTags(*file, propertyUpdates, static_cast<int>(rating), nullptr);
        }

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
        return lyrico::saveTags(*file, propertyUpdates, static_cast<int>(rating), &pictureList);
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
