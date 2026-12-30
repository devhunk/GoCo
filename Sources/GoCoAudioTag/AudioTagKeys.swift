// SPDX-License-Identifier: Apache-2.0
// Adapted from Replica0110/Lyrico (lyrico-audiotag/src/main/java/com/lonx/audiotag/model/AudioTagKeys.kt).
import Foundation

public enum AudioTagKeys {
    // These keys describe the same field. Clear obsolete spellings only when that field changes.
    private static let aliases: [String: [String]] = [
        "TITLE": ["TIT2"],
        "ARTIST": ["TPE1"],
        "ALBUM": ["TALB"],
        "GENRE": ["TCON"],
        "DATE": ["YEAR", "TYER", "TDAT"],
        "LANGUAGE": ["TLAN"],
        "TRACKNUMBER": ["TRACK", "TRCK"],
        "ALBUMARTIST": ["ALBUM ARTIST", "TPE2", "AART"],
        "DISCNUMBER": ["DISC", "TPOS", "DISKNUMBER"],
        "COMPOSER": ["TCOM", "©WRT"],
        "COMMENT": ["COMM"],
        "LYRICIST": ["TEXT", "LYRICS BY"],
        "LYRICS": ["UNSYNCED LYRICS", "USLT", "LYRIC", "LYRICSENG"],
        "COPYRIGHT": ["TCOP", "CPRO", "©CPY"],
        "RATING": ["POPM", "RATE"],
        "REPLAYGAIN_TRACK_GAIN": [],
        "REPLAYGAIN_TRACK_PEAK": [],
        "REPLAYGAIN_ALBUM_GAIN": [],
        "REPLAYGAIN_ALBUM_PEAK": [],
        "REPLAYGAIN_REFERENCE_LOUDNESS": [],
    ]

    // A display fallback may coexist with a standard field, so it never implies a deletion.
    private static let fallbacks: [String: [String]] = [
        "GENRE": ["STYLE", "SUBGENRE", "MOOD"],
        "ALBUMARTIST": ["ALBUMARTISTSORT"],
        "COMMENT": ["DESCRIPTION"],
        "LYRICIST": ["WRITER"],
    ]

    private static let readKeysMap: [String: [String]] = aliases.mapValues { names in
        names
    }.reduce(into: [String: [String]]()) { result, entry in
        let (key, names) = entry
        result[key] = [key] + names + (fallbacks[key] ?? [])
    }

    private static let reservedKeys: Set<String> = {
        var set = Set<String>()
        for keys in readKeysMap.values {
            set.formUnion(keys)
        }
        set.formUnion(["PICTURE", "TIT1", "COVER ART (FRONT)", "COVER ART (BACK)"])
        return set
    }()

    public static let ratingKeys: Set<String> = ["RATING", "POPM", "RATE"]

    public static func isReserved(_ key: String) -> Bool {
        reservedKeys.contains(key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }

    public static func aliasesFor(_ key: String) -> [String] {
        aliases[key] ?? []
    }

    static func readKeys(_ key: String) -> [String] {
        readKeysMap[key] ?? [key]
    }

    private static func keyPriority(rawKey: String, trimmed: String, canonical: String) -> Int {
        if rawKey == canonical { return 3 }
        if trimmed == canonical { return 2 }
        if rawKey == trimmed { return 1 }
        return 0
    }

    static func expandUpdates(_ updates: [String: String]) -> [String: String] {
        let sortedEntries = updates.sorted { lhs, rhs in
            let lhsTrimmed = lhs.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let rhsTrimmed = rhs.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let lhsUpper = lhsTrimmed.uppercased()
            let rhsUpper = rhsTrimmed.uppercased()
            let lhsPriority = keyPriority(rawKey: lhs.key, trimmed: lhsTrimmed, canonical: lhsUpper)
            let rhsPriority = keyPriority(rawKey: rhs.key, trimmed: rhsTrimmed, canonical: rhsUpper)
            if lhsPriority != rhsPriority {
                return lhsPriority > rhsPriority
            }
            return lhs.key < rhs.key
        }

        var resolvedByUpper = [String: (key: String, value: String)]()
        for (rawKey, value) in sortedEntries {
            let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let upper = trimmed.uppercased()
            guard resolvedByUpper[upper] == nil else { continue }
            let key = aliases[upper] != nil ? upper : trimmed
            resolvedByUpper[upper] = (key: key, value: value)
        }

        let sortedUpperKeys = resolvedByUpper.keys.sorted()
        var clearedAliases = Set<String>()
        for upper in sortedUpperKeys {
            guard let entry = resolvedByUpper[upper] else { continue }
            for alias in aliasesFor(entry.key) {
                clearedAliases.insert(alias.uppercased())
            }
        }

        // Canonical keys win over any alias (including lowercase/mixed-case variants).
        var expanded = [String: String]()
        for upper in sortedUpperKeys {
            guard let entry = resolvedByUpper[upper], !clearedAliases.contains(upper) else { continue }
            expanded[entry.key] = entry.value
            for alias in aliasesFor(entry.key) {
                expanded[alias] = ""
            }
        }
        return expanded
    }
}
