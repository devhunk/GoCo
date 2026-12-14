// SPDX-License-Identifier: GPL-3.0-only
// Adapted from youshen2/MeloX, commit a41ea0e1e1fa69fb543d827b853fe3aff5420951.
// Source: MeloX/Core/Lyrics/LyricModels.swift
// Adapted for integration with GoCo. See ThirdPartyNotices/MeloX.md.
import Foundation

 public struct LyricSyllable: Identifiable, Hashable, Sendable {
     public let text: String
     public let startTime: TimeInterval
     public let endTime: TimeInterval

     public init(text: String, startTime: TimeInterval, endTime: TimeInterval) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
    }

     public var id: String {
        "\(startTime)-\(endTime)-\(text)"
    }
}

 public enum LyricLineTimingKind: Hashable, Sendable {
    /// The line carries an authored content duration, usually from YRC.
    case precise

    /// LRC only tells us when this line is replaced by the next one. Its
    /// inferred display duration must not be treated as sung-content timing.
    case lineSynchronized
}

 public enum LyricAgentAlignment: Hashable, Sendable {
    case normal
    case flipped
}

 public enum LyricAgentKind: Hashable, Sendable {
    case person
    case group
}

 public struct LyricAgent: Hashable, Sendable {
     public let identifier: String
     public let displayName: String
     public let kind: LyricAgentKind
     public let alignment: LyricAgentAlignment
}

 public enum LyricVocalistsType: Hashable, Sendable {
    case single
    case duet
    case group

     public static func resolve(in lines: [TimedLyricLine]) -> LyricVocalistsType {
        let agents = lines.compactMap(\.agent)
        let personIdentifiers = Set(
            agents
                .filter { $0.kind == .person }
                .map(\.identifier)
        )
        if agents.contains(where: { $0.kind == .group })
            || personIdentifiers.count > 2 {
            return .group
        }
        return personIdentifiers.count == 2 ? .duet : .single
    }
}

 public enum LyricBackgroundVocalsPosition: Hashable, Sendable {
    case beforePrimary
    case afterPrimary
}

 public struct LyricBackgroundVocal: Hashable, Sendable {
     public let time: TimeInterval
     public let duration: TimeInterval?
     public let text: String
     public let syllables: [LyricSyllable]
     public let translation: String?
     public let position: LyricBackgroundVocalsPosition

     public func lyricLine(
        parentID: TimedLyricLine.ID,
        agent: LyricAgent?
    ) -> TimedLyricLine {
        TimedLyricLine(
            id: "\(parentID):background-vocal",
            time: time,
            duration: duration,
            text: text,
            syllables: syllables,
            translation: translation,
            agent: agent
        )
    }
}

 public struct TimedLyricLine: Identifiable, Hashable, Sendable {
     public let id: String
     public let time: TimeInterval
     public let duration: TimeInterval?
     public let timingKind: LyricLineTimingKind
     public let text: String
     public let syllables: [LyricSyllable]
     public let romanization: String?
     public let romanizationSyllables: [LyricSyllable]
     public let translation: String?
     public let agent: LyricAgent?
     public let backgroundVocal: LyricBackgroundVocal?

     public init(
        id: String? = nil,
        time: TimeInterval,
        duration: TimeInterval? = nil,
        timingKind: LyricLineTimingKind = .precise,
        text: String,
        syllables: [LyricSyllable] = [],
        romanization: String? = nil,
        romanizationSyllables: [LyricSyllable] = [],
        translation: String? = nil,
        agent: LyricAgent? = nil,
        backgroundVocal: LyricBackgroundVocal? = nil
    ) {
        self.id = id ?? Self.fallbackID(
            time: time,
            text: text
        )
        self.time = time
        self.duration = duration
        self.timingKind = timingKind
        self.text = text
        self.syllables = syllables
        self.romanization = romanization
        self.romanizationSyllables = romanizationSyllables
        self.translation = translation
        self.agent = agent
        self.backgroundVocal = backgroundVocal
    }

     public init(
        id: String,
        copying line: TimedLyricLine
    ) {
        self.init(
            id: id,
            time: line.time,
            duration: line.duration,
            timingKind: line.timingKind,
            text: line.text,
            syllables: line.syllables,
            romanization: line.romanization,
            romanizationSyllables: line.romanizationSyllables,
            translation: line.translation,
            agent: line.agent,
            backgroundVocal: line.backgroundVocal
        )
    }

     public var isSyllableSynced: Bool {
        !syllables.isEmpty
    }

     public static func fallbackID(
        time: TimeInterval,
        text: String
    ) -> String {
        "line:\(time.bitPattern):\(Self.stableTextHash(text))"
    }

     public static func stableTextHash(_ text: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

     public func attachingTranslation(_ translation: String?) -> TimedLyricLine {
        TimedLyricLine(
            id: id,
            time: time,
            duration: duration,
            timingKind: timingKind,
            text: text,
            syllables: syllables,
            romanization: romanization,
            romanizationSyllables: romanizationSyllables,
            translation: translation,
            agent: agent,
            backgroundVocal: backgroundVocal
        )
    }

     public func attachingRomanization(
        _ romanization: String?,
        romanizationSyllables: [LyricSyllable] = []
    ) -> TimedLyricLine {
        TimedLyricLine(
            id: id,
            time: time,
            duration: duration,
            timingKind: timingKind,
            text: text,
            syllables: syllables,
            romanization: romanization,
            romanizationSyllables: romanizationSyllables,
            translation: translation,
            agent: agent,
            backgroundVocal: backgroundVocal
        )
    }

     public func attachingAgent(
        _ agent: LyricAgent?,
        text: String? = nil,
        syllables: [LyricSyllable]? = nil
    ) -> TimedLyricLine {
        TimedLyricLine(
            id: id,
            time: time,
            duration: duration,
            timingKind: timingKind,
            text: text ?? self.text,
            syllables: syllables ?? self.syllables,
            romanization: romanization,
            romanizationSyllables: romanizationSyllables,
            translation: translation,
            agent: agent,
            backgroundVocal: backgroundVocal
        )
    }

}
