import Foundation

 public struct LyricResponse: Codable {
     public struct LyricBody: Codable {
         public let lyric: String?
    }

     public let lrc: LyricBody?
     public var tlyric: LyricBody?
     public let romalrc: LyricBody?
    /// Word timing for karaoke: native YRC or normalized third-party QRC/KRC.
    /// Only present when the source provides word-by-word lyrics.
     public let yrc: LyricBody?
     public let ytlrc: LyricBody?
     public let yromalrc: LyricBody?
     public let lyricUser: LyricContributor?
     public let transUser: LyricContributor?
     public let nolyric: Bool?
     public let uncollected: Bool?
     public var pureMusic: Bool? = nil
    /// Curated TTML, preserved so the shared timeline parser can retain
    /// word timing, vocal roles and background vocals.
     public var ttml: LyricBody? = nil
}

 public struct LyricContributor: Codable {
     public let nickname: String?
}

// MARK: - Song URL
