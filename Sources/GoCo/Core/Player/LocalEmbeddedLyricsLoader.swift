import Foundation
import GoCoMusicKit
#if canImport(GoCoAudioTag)
import GoCoAudioTag
#endif

/// Loads lyrics embedded inside an imported local audio file and converts them
/// to `LyricResponse` without ever hitting the network.
public enum LocalEmbeddedLyricsLoader {
    public static func load(for track: Track, library: LocalTrackLibrary = .shared) async -> LyricResponse? {
        guard track.isGoCoLocal else { return nil }
        guard let record = await library.record(for: track.id) else { return nil }
        let audioURL = record.audioURL(in: library.directory)
        guard FileManager.default.fileExists(atPath: audioURL.path) else { return nil }

        #if canImport(GoCoAudioTag)
        guard let tag = try? AudioTagReader.read(url: audioURL, readPictures: false) else {
            return nil
        }
        return EmbeddedLyricsConverter.convert(tag.lyrics)
        #else
        return nil
        #endif
    }
}
