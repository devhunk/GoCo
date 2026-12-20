import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Embedded Lyrics Converter")
struct EmbeddedLyricsConverterTests {
    @Test("空字符串、空白、无时间轴文本与仅含元数据的标签均返回 nil")
    func returnsNilForUntimedOrEmptyInputs() {
        #expect(EmbeddedLyricsConverter.convert(nil) == nil)
        #expect(EmbeddedLyricsConverter.convert("") == nil)
        #expect(EmbeddedLyricsConverter.convert("   \n\t  ") == nil)
        #expect(EmbeddedLyricsConverter.convert("Just plain lyrics\nWithout timestamps") == nil)
        #expect(EmbeddedLyricsConverter.convert("[ti:Song]\n[ar:Artist]\n[offset:500]") == nil)
        #expect(EmbeddedLyricsConverter.convert("[00:05.00]   \n[00:10.00]") == nil)
    }

    @Test("标准 LRC 解析并支持多种时间戳格式与压缩行")
    func convertsPlainLRC() throws {
        let raw = """
        \u{feff}[ti:Demo]
        [ar:Artist]
        [00:01]First line
        [00:03.50]Second line
        [00:05.125]Third line
        [00:07:20]Colon centiseconds
        [00:10.00][00:20.00]Chorus
        """

        let response = try #require(EmbeddedLyricsConverter.convert(raw))
        #expect(response.yrc == nil)
        #expect(response.tlyric == nil)
        #expect(response.ttml == nil)

        let parsed = LyricsParser.parse(response)
        #expect(parsed.lines.count == 6)
        #expect(parsed.lines.map(\.text) == [
            "First line",
            "Second line",
            "Third line",
            "Colon centiseconds",
            "Chorus",
            "Chorus",
        ])
        #expect(abs(parsed.lines[0].time - 1.0) < 0.001)
        #expect(abs(parsed.lines[1].time - 3.5) < 0.001)
        #expect(abs(parsed.lines[2].time - 5.125) < 0.001)
        #expect(abs(parsed.lines[3].time - 7.2) < 0.001)
        #expect(abs(parsed.lines[4].time - 10.0) < 0.001)
        #expect(abs(parsed.lines[5].time - 20.0) < 0.001)
        #expect(parsed.synchronizedLines.allSatisfy { !$0.isSyllableSynced })
    }

    @Test("正 offset 提前歌词并钳制到 0，且不会把不同原始时间戳误合并为双语")
    func positiveOffsetAdvancesLyricsAndClampsSafely() throws {
        let raw = """
        [offset:500]
        [00:00.10]Too early A
        [00:00.30]Too early B
        [00:02.00]Shifted line
        """

        let response = try #require(EmbeddedLyricsConverter.convert(raw))
        #expect(response.tlyric == nil)

        let parsed = LyricsParser.parse(response)
        #expect(parsed.lines.count == 3)
        #expect(parsed.lines.map(\.text) == ["Too early A", "Too early B", "Shifted line"])
        #expect(abs(parsed.lines[0].time - 0.0) < 0.001)
        #expect(abs(parsed.lines[1].time - 0.0) < 0.001)
        #expect(abs(parsed.lines[2].time - 1.5) < 0.001)
    }

    @Test("负 offset 延后歌词")
    func negativeOffsetDelaysLyrics() throws {
        let raw = """
        [offset:-500]
        [00:02.00]Delayed line
        [00:04.25]Second delayed
        """

        let response = try #require(EmbeddedLyricsConverter.convert(raw))
        let parsed = LyricsParser.parse(response)
        #expect(parsed.lines.count == 2)
        #expect(abs(parsed.lines[0].time - 2.5) < 0.001)
        #expect(abs(parsed.lines[1].time - 4.75) < 0.001)
    }

    @Test("相同时间戳的多行歌词按主歌词、译文与罗马音分组，并忽略重复行")
    func groupsBilingualAndRomanizedDuplicateTimestamps() throws {
        let raw = """
        [00:01.00]Hello world
        [00:01.00]Hello world
        [00:01.00]你好世界
        [00:01.00]ni hao shi jie
        [00:05.00]Only one
        """

        let response = try #require(EmbeddedLyricsConverter.convert(raw))
        #expect(response.lrc?.lyric == "[00:01.000]Hello world\n[00:05.000]Only one")
        #expect(response.tlyric?.lyric == "[00:01.000]你好世界")
        #expect(response.romalrc?.lyric == "[00:01.000]ni hao shi jie")

        let timed = LyricsParser.parseTimed(response).lines
        #expect(timed.count == 2)
        #expect(timed[0].text == "Hello world")
        #expect(timed[0].translation == "你好世界")
        #expect(timed[0].romanization == "ni hao shi jie")
        #expect(timed[1].translation == nil)
    }

    @Test("Enhanced LRC 转换为 YRC 后通过 LyricsParser 保持逐字时间轴与译文")
    func convertsEnhancedLRCToYRCWithSyllableTimings() throws {
        let raw = """
        [offset:200]
        [00:01.20]<00:01.20>Hel<00:01.45>lo <00:01.80>world<00:02.40>
        [00:01.20]你好世界
        [00:03.20]<00:03.200>Go<00:03.600>Co
        [00:05.20]Interlude
        """

        let response = try #require(EmbeddedLyricsConverter.convert(raw))
        #expect(response.yrc != nil)
        #expect(response.lrc?.lyric?.contains("<") == false)
        #expect(response.lrc?.lyric?.contains("Hello world") == true)
        #expect(response.tlyric?.lyric == "[00:01.000]你好世界")

        let parsed = LyricsParser.parse(response)
        let lines = parsed.synchronizedLines
        #expect(lines.count == 3)

        let first = lines[0]
        #expect(first.isSyllableSynced)
        #expect(first.text == "Hello world")
        #expect(first.translation == "你好世界")
        #expect(first.syllables.count == 3)
        #expect(first.syllables.map(\.text) == ["Hel", "lo ", "world"])
        #expect(abs(first.syllables[0].startTime - 1.0) < 0.001)
        #expect(abs(first.syllables[0].endTime - 1.25) < 0.001)
        #expect(abs(first.syllables[1].startTime - 1.25) < 0.001)
        #expect(abs(first.syllables[1].endTime - 1.6) < 0.001)
        #expect(abs(first.syllables[2].startTime - 1.6) < 0.001)
        #expect(abs(first.syllables[2].endTime - 2.2) < 0.001)

        let second = lines[1]
        #expect(second.isSyllableSynced)
        #expect(second.text == "GoCo")
        #expect(second.syllables.count == 2)
        #expect(abs(second.syllables[0].startTime - 3.0) < 0.001)
        #expect(abs(second.syllables[0].endTime - 3.4) < 0.001)
        #expect(abs(second.syllables[1].startTime - 3.4) < 0.001)
        #expect(abs(second.syllables[1].endTime - 5.0) < 0.001)

        #expect(lines[2].text == "Interlude")
    }

    @Test("TTML 内嵌歌词原样透传并可由 LyricsParser 解析")
    func passesThroughTTML() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xml:lang="en">
          <body>
            <div>
              <p begin="00:01.000" end="00:03.000">
                <span begin="00:01.000" end="00:01.800">Hello </span>
                <span begin="00:01.800" end="00:03.000">World</span>
              </p>
            </div>
          </body>
        </tt>
        """

        let response = try #require(EmbeddedLyricsConverter.convert("  \(ttml)\n"))
        #expect(response.ttml?.lyric == ttml)
        #expect(response.lrc == nil)
        #expect(response.yrc == nil)

        let parsed = LyricsParser.parse(response)
        #expect(parsed.lines.count == 1)
        #expect(parsed.synchronizedLines[0].isSyllableSynced)
        #expect(parsed.synchronizedLines[0].text == "Hello World")
    }
}
