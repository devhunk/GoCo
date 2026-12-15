import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("GoCo run log")
struct RunLogTests {
    @Test func redactsCredentialsURLsSearchAndLocalPaths() {
        let input = """
        Authorization: Bearer secret123 Cookie: MUSIC_U=session-cookie; foo=bar
        https://cdn.example.test/audio/song.flac?token=query-secret#fragment
        /Users/hunk/Music/song.flac search=周杰伦
        token=plain-secret
        """

        let output = GoCoLogRedactor.redact(input)

        #expect(output.contains("authorization=[redacted]"))
        #expect(output.contains("cookie=[redacted]"))
        #expect(output.contains("https://cdn.example.test/<redacted>"))
        #expect(output.contains("<local-path>"))
        #expect(output.contains("search=[redacted]"))
        #expect(output.contains("token=[redacted]"))
        #expect(!output.contains("secret123"))
        #expect(!output.contains("MUSIC_U"))
        #expect(!output.contains("query-secret"))
        #expect(!output.contains("周杰伦"))
        #expect(!output.contains("/Users/hunk"))
        #expect(!output.contains("plain-secret"))
    }

    @Test func storeWritesParseableBoundedLines() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoCoRunLogTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("run.log")
        let store = GoCoRunLogStore(fileURL: fileURL, maximumBytes: 512)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        for index in 0..<40 {
            store.write(
                index.isMultiple(of: 9) ? .error : .info,
                category: .transfer,
                message: "event-\(index) trackID=\(index)",
                at: now
            )
        }

        let text = await store.read()
        let data = try Data(contentsOf: fileURL)
        let entries = GoCoRunLog.parse(text)

        #expect(data.count <= 512)
        #expect(text.contains("event-39"))
        #expect(!text.contains("event-0 "))
        #expect(entries.last?.message == "event-39 trackID=39")
        #expect(entries.last?.category == GoCoLogCategory.transfer.rawValue)
        #expect(entries.contains(where: { $0.level == .error && $0.isProblem }))
    }

    @Test func clearRemovesTheLog() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoCoRunLogClear-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("run.log")
        let store = GoCoRunLogStore(fileURL: fileURL)

        store.write(.info, category: .app, message: "before-clear")
        let beforeClear = await store.read()
        #expect(beforeClear.contains("before-clear"))
        await store.clear()
        let afterClear = await store.read()
        #expect(afterClear.isEmpty)
    }

    @Test func exportAddsProductHeader() {
        let text = GoCoRunLog.exportText("01-01 00:00:00.000 [应用][信息] hello")
        #expect(text.contains("# GoCo 运行日志"))
        #expect(text.contains("hello"))
    }
}
