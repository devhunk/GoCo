// SPDX-License-Identifier: GPL-3.0-only
// Adapted from youshen2/MeloX, commit a41ea0e1e1fa69fb543d827b853fe3aff5420951.
// Source: MeloX/Features/Player/Lyrics/Shared/LyricGlowTextRenderer.swift
// Adapted for integration with GoCo. See ThirdPartyNotices/MeloX.md.
import Foundation

 public struct LyricTimingTextAttribute: Hashable, Sendable {
     public let startTime: TimeInterval
     public let endTime: TimeInterval
     public let syllableStartTime: TimeInterval
     public let syllableEndTime: TimeInterval
     public let characterIndex: Int
     public let characterCount: Int
     public let wordStartTime: TimeInterval
     public let wordEndTime: TimeInterval
     public let wordCharacterIndex: Int
     public let wordCharacterCount: Int
     public let usesWordTimingForLongTone: Bool
     public let isWhitespace: Bool
}

 public enum LyricsLongSyllableDetectionMode { case word, character }
