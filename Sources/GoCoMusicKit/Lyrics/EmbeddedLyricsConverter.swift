import Foundation

/// Converts embedded audio tag lyrics (TTML, Enhanced LRC, or plain LRC) into
/// `LyricResponse` so local tracks flow through the exact same parsing and
/// rendering pipeline as streamed lyrics.
public enum EmbeddedLyricsConverter {
    public static func convert(_ raw: String?) -> LyricResponse? {
        guard let raw else { return nil }
        let trimmed = raw
            .replacingOccurrences(of: "\u{feff}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lowercased = trimmed.lowercased()
        if lowercased.contains("<tt"), lowercased.contains("</tt>") {
            var response = LyricResponse(
                lrc: nil, tlyric: nil, romalrc: nil, yrc: nil,
                ytlrc: nil, yromalrc: nil, lyricUser: nil,
                transUser: nil, nolyric: nil, uncollected: nil
            )
            response.ttml = .init(lyric: trimmed)
            return response
        }

        let lines = trimmed.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
        let offsetMs = parseOffsetMilliseconds(in: lines)

        var parsedEntries: [ParsedEntry] = []
        var nextOriginalIndex = 0

        for rawLine in lines {
            let line = String(rawLine)
            let leading = extractLeadingTimestamps(from: line)
            guard !leading.timestampsMs.isEmpty else { continue }

            let body = leading.remainder
            let wordMatches = wordTimestampRanges(in: body)
            let hasInlineTimings = !wordMatches.isEmpty
            let plainText = stripWordTimestamps(from: body)
                .trimmingCharacters(in: .whitespaces)
            guard !plainText.isEmpty else { continue }

            let baseRawMs = leading.timestampsMs[0]
            for rawMs in leading.timestampsMs {
                let effectiveMs = max(0, rawMs - offsetMs)
                let deltaMs = hasInlineTimings ? (rawMs - baseRawMs) : 0
                parsedEntries.append(
                    ParsedEntry(
                        rawMs: rawMs,
                        effectiveMs: effectiveMs,
                        originalIndex: nextOriginalIndex,
                        plainText: plainText,
                        rawBody: body,
                        wordMatches: wordMatches,
                        wordShiftMs: deltaMs - offsetMs,
                        hasInlineTimings: hasInlineTimings
                    )
                )
                nextOriginalIndex += 1
            }
        }

        guard !parsedEntries.isEmpty else { return nil }

        parsedEntries.sort {
            if $0.effectiveMs != $1.effectiveMs {
                return $0.effectiveMs < $1.effectiveMs
            }
            if $0.rawMs != $1.rawMs {
                return $0.rawMs < $1.rawMs
            }
            return $0.originalIndex < $1.originalIndex
        }

        // Group lines that share the exact same raw timestamp so bilingual
        // secondary lines attach cleanly without colliding with lines that
        // merely clamped to 0ms after applying a positive [offset:].
        var groups: [TimestampGroup] = []
        for entry in parsedEntries {
            if let lastIndex = groups.indices.last,
               groups[lastIndex].rawMs == entry.rawMs {
                groups[lastIndex].entries.append(entry)
            } else {
                groups.append(TimestampGroup(rawMs: entry.rawMs, effectiveMs: entry.effectiveMs, entries: [entry]))
            }
        }

        let resolvedGroups = groups.map(resolveGroup)
        let isEnhanced = resolvedGroups.contains { $0.primary.hasInlineTimings }

        var lrcLines: [String] = []
        var tlyricLines: [String] = []
        var romalrcLines: [String] = []
        var yrcLines: [String] = []

        for index in resolvedGroups.indices {
            let group = resolvedGroups[index]
            let stamp = formatLRCTimestamp(milliseconds: group.effectiveMs)
            lrcLines.append(stamp + group.primary.plainText)

            if let translation = group.translation {
                tlyricLines.append(stamp + translation)
            }
            if let romanization = group.romanization {
                romalrcLines.append(stamp + romanization)
            }

            if isEnhanced {
                let nextStartMs = resolvedGroups[(index + 1)...]
                    .first { $0.effectiveMs > group.effectiveMs }?
                    .effectiveMs
                yrcLines.append(buildYRCLine(for: group.primary, nextLineStartMs: nextStartMs))
            }
        }

        return LyricResponse(
            lrc: .init(lyric: lrcLines.joined(separator: "\n")),
            tlyric: tlyricLines.isEmpty ? nil : .init(lyric: tlyricLines.joined(separator: "\n")),
            romalrc: romalrcLines.isEmpty ? nil : .init(lyric: romalrcLines.joined(separator: "\n")),
            yrc: yrcLines.isEmpty ? nil : .init(lyric: yrcLines.joined(separator: "\n")),
            ytlrc: nil,
            yromalrc: nil,
            lyricUser: nil,
            transUser: nil,
            nolyric: nil,
            uncollected: nil
        )
    }

    // MARK: - Internal types

    private struct ParsedEntry {
        let rawMs: Int
        let effectiveMs: Int
        let originalIndex: Int
        let plainText: String
        let rawBody: String
        let wordMatches: [WordMatch]
        let wordShiftMs: Int
        let hasInlineTimings: Bool
    }

    private struct TimestampGroup {
        let rawMs: Int
        let effectiveMs: Int
        var entries: [ParsedEntry]
    }

    private struct ResolvedGroup {
        let effectiveMs: Int
        let primary: ParsedEntry
        let translation: String?
        let romanization: String?
    }

    private struct WordMatch {
        let fullRange: NSRange
        let rawMs: Int
    }

    private struct WordToken {
        var text: String
        let startMs: Int
        var endHintMs: Int?
    }

    // MARK: - Group resolution

    private static func resolveGroup(_ group: TimestampGroup) -> ResolvedGroup {
        let primaryIndex = group.entries.firstIndex { $0.hasInlineTimings } ?? 0
        let primary = group.entries[primaryIndex]

        var seen: Set<String> = [primary.plainText]
        var secondaries: [String] = []
        for (index, entry) in group.entries.enumerated() where index != primaryIndex {
            guard !seen.contains(entry.plainText) else { continue }
            seen.insert(entry.plainText)
            secondaries.append(entry.plainText)
        }

        return ResolvedGroup(
            effectiveMs: group.effectiveMs,
            primary: primary,
            translation: secondaries.first,
            romanization: secondaries.count > 1 ? secondaries[1] : nil
        )
    }

    // MARK: - YRC generation

    private static func buildYRCLine(for entry: ParsedEntry, nextLineStartMs: Int?) -> String {
        guard entry.hasInlineTimings else {
            let durationMs = max(1, (nextLineStartMs.map { $0 - entry.effectiveMs }) ?? tailFallbackMs(for: entry.plainText))
            return "[\(entry.effectiveMs),\(durationMs)]\(entry.plainText)"
        }

        let storage = entry.rawBody as NSString
        var tokens: [WordToken] = []

        let firstLocation = entry.wordMatches[0].fullRange.location
        if firstLocation > 0 {
            let prefix = storage.substring(with: NSRange(location: 0, length: firstLocation))
            if !prefix.trimmingCharacters(in: .whitespaces).isEmpty {
                tokens.append(WordToken(text: prefix, startMs: entry.effectiveMs, endHintMs: nil))
            }
        }

        for (index, match) in entry.wordMatches.enumerated() {
            let wordStartMs = max(0, match.rawMs + entry.wordShiftMs)
            let textStart = NSMaxRange(match.fullRange)
            let textEnd = index + 1 < entry.wordMatches.count
                ? entry.wordMatches[index + 1].fullRange.location
                : storage.length
            let fragment = textEnd > textStart
                ? storage.substring(with: NSRange(location: textStart, length: textEnd - textStart))
                : ""

            if fragment.isEmpty {
                if !tokens.isEmpty, tokens[tokens.count - 1].endHintMs == nil {
                    tokens[tokens.count - 1].endHintMs = wordStartMs
                }
                continue
            }

            if fragment.trimmingCharacters(in: .whitespaces).isEmpty {
                if !tokens.isEmpty {
                    tokens[tokens.count - 1].text += fragment
                    if tokens[tokens.count - 1].endHintMs == nil {
                        tokens[tokens.count - 1].endHintMs = wordStartMs
                    }
                }
                continue
            }

            tokens.append(WordToken(text: fragment, startMs: wordStartMs, endHintMs: nil))
        }

        if let first = tokens.first {
            tokens[0].text = first.text.replacingOccurrences(of: #"^\s+"#, with: "", options: .regularExpression)
        }
        if let last = tokens.last {
            tokens[tokens.count - 1].text = last.text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        }
        tokens.removeAll { $0.text.isEmpty }

        guard !tokens.isEmpty else {
            let durationMs = max(1, (nextLineStartMs.map { $0 - entry.effectiveMs }) ?? tailFallbackMs(for: entry.plainText))
            return "[\(entry.effectiveMs),\(durationMs)]\(entry.plainText)"
        }

        var parts: [String] = []
        parts.reserveCapacity(tokens.count)
        var lastEndMs = tokens[0].startMs

        for index in tokens.indices {
            let token = tokens[index]
            let nextBoundary: Int?
            if let hint = token.endHintMs, hint > token.startMs {
                nextBoundary = hint
            } else if index + 1 < tokens.count {
                nextBoundary = tokens[index + 1].startMs
            } else if let nextLineStartMs, nextLineStartMs > token.startMs {
                nextBoundary = nextLineStartMs
            } else {
                nextBoundary = nil
            }

            let rawDuration = nextBoundary.map { $0 - token.startMs } ?? tailFallbackMs(for: token.text)
            let durationMs = max(1, rawDuration)
            parts.append("(\(token.startMs),\(durationMs),0)\(token.text)")
            lastEndMs = max(lastEndMs, token.startMs + durationMs)
        }

        let lineStartMs = tokens[0].startMs
        let lineDurationMs = max(1, lastEndMs - lineStartMs)
        return "[\(lineStartMs),\(lineDurationMs)]\(parts.joined())"
    }

    private static func tailFallbackMs(for text: String) -> Int {
        let count = max(1, text.trimmingCharacters(in: .whitespacesAndNewlines).count)
        return max(300, min(2_000, count * 200))
    }

    // MARK: - Timestamp parsing & formatting

    private static func parseOffsetMilliseconds(in lines: [Substring]) -> Int {
        var offset = 0
        for rawLine in lines {
            let line = String(rawLine)
            let range = NSRange(line.startIndex..., in: line)
            guard let match = offsetExpression.firstMatch(in: line, range: range),
                  match.range.location == 0,
                  let value = Int((line as NSString).substring(with: match.range(at: 1))) else {
                continue
            }
            offset = value
        }
        return offset
    }

    private static func extractLeadingTimestamps(from line: String) -> (timestampsMs: [Int], remainder: String) {
        let storage = line as NSString
        var cursor = 0
        var timestamps: [Int] = []

        while cursor < storage.length {
            let remainingRange = NSRange(location: cursor, length: storage.length - cursor)
            guard let match = leadingTimestampExpression.firstMatch(in: line, range: remainingRange),
                  match.range.location == cursor,
                  let ms = parseTimestampMs(match: match, storage: storage) else {
                break
            }
            timestamps.append(ms)
            cursor = NSMaxRange(match.range)
        }

        let remainder = cursor < storage.length ? storage.substring(from: cursor) : ""
        return (timestamps, remainder)
    }

    private static func wordTimestampRanges(in body: String) -> [WordMatch] {
        let storage = body as NSString
        let range = NSRange(location: 0, length: storage.length)
        return wordTimestampExpression.matches(in: body, range: range).compactMap { match in
            guard let ms = parseTimestampMs(match: match, storage: storage) else { return nil }
            return WordMatch(fullRange: match.range, rawMs: ms)
        }
    }

    private static func stripWordTimestamps(from body: String) -> String {
        let range = NSRange(body.startIndex..., in: body)
        return wordTimestampExpression.stringByReplacingMatches(in: body, range: range, withTemplate: "")
    }

    private static func parseTimestampMs(match: NSTextCheckingResult, storage: NSString) -> Int? {
        let minutesRange = match.range(at: 1)
        let secondsRange = match.range(at: 2)
        guard minutesRange.location != NSNotFound,
              secondsRange.location != NSNotFound,
              let minutes = Int(storage.substring(with: minutesRange)),
              let seconds = Int(storage.substring(with: secondsRange)),
              minutes >= 0, seconds >= 0, minutes < 100_000 else {
            return nil
        }

        let fractionRange = match.range(at: 3)
        let fractionMs: Int
        if fractionRange.location != NSNotFound {
            let fractionString = storage.substring(with: fractionRange)
            switch fractionString.count {
            case 0:
                fractionMs = 0
            case 1:
                fractionMs = (Int(fractionString) ?? 0) * 100
            case 2:
                fractionMs = (Int(fractionString) ?? 0) * 10
            case 3:
                fractionMs = Int(fractionString) ?? 0
            default:
                if let value = Double("0.\(fractionString)") {
                    fractionMs = SafeNumericConversion.roundedNonNegativeInt(value * 1_000)
                } else {
                    fractionMs = 0
                }
            }
        } else {
            fractionMs = 0
        }

        let (minuteMs, minOverflow) = Int64(minutes).multipliedReportingOverflow(by: 60_000)
        let (secondMs, secOverflow) = Int64(seconds).multipliedReportingOverflow(by: 1_000)
        if minOverflow || secOverflow {
            return SafeNumericConversion.maxInt32CompatibleValue
        }
        let total = minuteMs.addingReportingOverflow(secondMs)
        let withFraction = total.partialValue.addingReportingOverflow(Int64(fractionMs))
        if total.overflow || withFraction.overflow {
            return SafeNumericConversion.maxInt32CompatibleValue
        }
        return Int(min(max(withFraction.partialValue, 0), Int64(SafeNumericConversion.maxInt32CompatibleValue)))
    }

    private static func formatLRCTimestamp(milliseconds: Int) -> String {
        let clamped = max(0, milliseconds)
        return String(format: "[%02d:%02d.%03d]", clamped / 60_000, (clamped / 1_000) % 60, clamped % 1_000)
    }

    private static let offsetExpression = try! NSRegularExpression(
        pattern: #"^\s*\[offset\s*:\s*([+-]?\d+)\s*\]\s*$"#,
        options: [.caseInsensitive]
    )

    private static let leadingTimestampExpression = try! NSRegularExpression(
        pattern: #"\s*\[(\d+):(\d+)(?:[\.:](\d+))?\]"#
    )

    private static let wordTimestampExpression = try! NSRegularExpression(
        pattern: #"<(\d+):(\d+)(?:[\.:](\d+))?>"#
    )
}
