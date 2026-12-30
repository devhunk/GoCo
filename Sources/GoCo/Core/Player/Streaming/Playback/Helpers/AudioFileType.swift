#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 27/05/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import AudioToolbox
import Foundation

/// mapping from mime types to `AudioFileTypeID`
let fileTypesFromMimeType: [String: AudioFileTypeID] =
    [
        "audio/mp3": kAudioFileMP3Type,
        "audio/mpg": kAudioFileMP3Type,
        "audio/mpeg": kAudioFileMP3Type,
        "audio/wav": kAudioFileWAVEType,
        "audio/x-wav": kAudioFileWAVEType,
        "audio/vnd.wav": kAudioFileWAVEType,
        "audio/aifc": kAudioFileAIFCType,
        "audio/aiff": kAudioFileAIFFType,
        "audio/x-m4a": kAudioFileM4AType,
        "audio/x-mp4": kAudioFileMPEG4Type,
        "audio/m4a": kAudioFileM4AType,
        "audio/mp4": kAudioFileMPEG4Type,
        "video/mp4": kAudioFileMPEG4Type,
        "audio/caf": kAudioFileCAFType,
        "audio/x-caf": kAudioFileCAFType,
        "audio/aac": kAudioFileAAC_ADTSType,
        "audio/aacp": kAudioFileAAC_ADTSType,
        "audio/ac3": kAudioFileAC3Type,
        "audio/3gp": kAudioFile3GPType,
        "video/3gp": kAudioFile3GPType,
        "audio/3gpp": kAudioFile3GPType,
        "video/3gpp": kAudioFile3GPType,
        "audio/3gp2": kAudioFile3GP2Type,
        "video/3gp2": kAudioFile3GP2Type,
        "audio/flac": kAudioFileFLACType,
        "audio/x-flac": kAudioFileFLACType
    ]

/// Method that converts mime type to AudioFileTypeID
/// - parameter mimeType: A `String` of the type to be converted, eg `audio/mp3`
/// - returns: `AudioFileTypeID` or 0 if not found
func audioFileType(mimeType: String) -> AudioFileTypeID {
    let normalized = mimeType
        .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        .first?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased() ?? ""
    guard let fileType = fileTypesFromMimeType[normalized] else { return 0 }
    return fileType
}

/// mapping from file extension to `AudioFileTypeID`
let fileTypesFromFileExtension: [String: AudioFileTypeID] =
    [
        "mp3": kAudioFileMP3Type,
        "wav": kAudioFileWAVEType,
        "aifc": kAudioFileAIFCType,
        "aiff": kAudioFileAIFFType,
        "m4a": kAudioFileM4AType,
        "mp4": kAudioFileMPEG4Type,
        "caf": kAudioFileCAFType,
        "aac": kAudioFileAAC_ADTSType,
        "ac3": kAudioFileAC3Type,
        "3gp": kAudioFile3GPType,
        "flac": kAudioFileFLACType,
    ]

func audioFileType(fileExtension: String) -> AudioFileTypeID {
    let normalized = fileExtension
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
    let key = normalized.hasPrefix(".") ? String(normalized.dropFirst()) : normalized
    guard let fileType = fileTypesFromFileExtension[key] else { return 0 }
    return fileType
}

/// Sniffs magic bytes for streams whose URL and MIME type do not identify FLAC.
/// - returns: `kAudioFileFLACType` when the leading bytes match FLAC (with optional ID3v2 header), otherwise `0`.
func audioFileType(sniffing data: Data) -> AudioFileTypeID {
    let flacMagic: [UInt8] = [0x66, 0x4C, 0x61, 0x43] // "fLaC"
    guard data.count >= 4 else { return 0 }
    let prefix = Array(data.prefix(10))
    if prefix.count >= 10, prefix[0] == 0x49, prefix[1] == 0x44, prefix[2] == 0x33 {
        let size = (Int(prefix[6] & 0x7F) << 21)
            | (Int(prefix[7] & 0x7F) << 14)
            | (Int(prefix[8] & 0x7F) << 7)
            | Int(prefix[9] & 0x7F)
        let footer = prefix[5] & 0x10 != 0 ? 10 : 0
        let index = 10 + size + footer
        guard data.count >= index + 4 else { return 0 }
        let magic = Array(data.dropFirst(index).prefix(4))
        return magic == flacMagic ? kAudioFileFLACType : 0
    }
    return Array(prefix.prefix(4)) == flacMagic ? kAudioFileFLACType : 0
}
#endif
