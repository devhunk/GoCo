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
        #expect(text.contains("# 详细日志"))
        #expect(text.contains("# 保留上限"))
        #expect(text.contains("hello"))
    }

    @Test func debugMessagesAreDroppedWhenVerboseDisabled() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoCoRunLogDebugOff-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("run.log")
        let store = GoCoRunLogStore(fileURL: fileURL)

        var evaluated = false
        store.writeDebug(category: .network, {
            evaluated = true
            return "should-not-write"
        }())

        let text = await store.read()
        #expect(!evaluated)
        #expect(text.isEmpty)
    }

    @Test func debugMessagesWriteAndParseWhenVerboseEnabled() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoCoRunLogDebugOn-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("run.log")
        let suiteName = "GoCoRunLogTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = GoCoRunLogStore(
            fileURL: fileURL,
            maximumBytes: 2_048,
            verboseMaximumBytes: 4_096,
            verboseDefaults: defaults,
            verboseKey: "verbose"
        )
        store.isVerboseEnabled = true
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        store.writeDebug(category: .network, "netease-ok host=interface.music.163.com path=/eapi/song/lyric status=200", at: now)
        store.writeDebug(category: .unblock, "source-hit source=qq quality=lossless elapsedMs=120", at: now)

        let text = await store.read()
        let entries = GoCoRunLog.parse(text)
        #expect(entries.count == 2)
        #expect(entries[0].category == GoCoLogCategory.network.rawValue)
        #expect(entries[0].level == .debug)
        #expect(!entries[0].isProblem)
        #expect(entries[1].category == GoCoLogCategory.unblock.rawValue)
        #expect(defaults.bool(forKey: "verbose"))
        #expect(await store.fileSizeBytes() == Data(text.utf8).count)
    }

    @Test func verboseModeExpandsRetentionLimit() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoCoRunLogLimit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("run.log")
        let store = GoCoRunLogStore(
            fileURL: fileURL,
            maximumBytes: 512,
            verboseMaximumBytes: 1_536
        )
        #expect(store.effectiveMaximumBytes == 512)
        store.isVerboseEnabled = true
        #expect(store.effectiveMaximumBytes == 1_536)

        let payload = String(repeating: "a", count: 80)
        for index in 0..<12 {
            store.write(.debug, category: .playback, message: "line-\(index) \(payload)")
        }
        let text = await store.read()
        let size = await store.fileSizeBytes()
        #expect(size > 512)
        #expect(size <= 1_536)
        #expect(text.contains("line-0"))
        #expect(text.contains("line-11"))
    }

    @Test func describeIncludesUnderlyingErrorAndRedactsSecrets() {
        let underlying = NSError(
            domain: NSURLErrorDomain,
            code: -1009,
            userInfo: [NSLocalizedDescriptionKey: "Failed token=secret-inner"]
        )
        let outer = NSError(
            domain: "com.iodevo.goco.test",
            code: 42,
            userInfo: [
                NSLocalizedDescriptionKey: "Request failed cookie=abc123",
                NSUnderlyingErrorKey: underlying
            ]
        )

        let description = GoCoRunLog.describe(outer)
        #expect(description.contains("com.iodevo.goco.test 42"))
        #expect(description.contains("<-"))
        #expect(description.contains("\(NSURLErrorDomain) -1009"))
        #expect(!description.contains("abc123"))
        #expect(!description.contains("secret-inner"))
    }

    @Test func redactorPreservesStructuredHostAndPathFields() {
        let line = "netease-ok host=interface.music.163.com path=/eapi/song/lyric status=200 elapsedMs=42"
        #expect(GoCoLogRedactor.redact(line) == line)
    }

    @Test func parseNormalizesLegacyWatchCategories() {
        let legacy = """
        01-01 00:00:00.000 [传表][信息] start trackID=1
        01-01 00:00:01.000 [回执][信息] ack trackID=1
        01-01 00:00:02.000 [库存][信息] sync count=3
        """
        let entries = GoCoRunLog.parse(legacy)
        #expect(entries.map(\.category) == ["手表传输", "传输确认", "手表曲库"])
    }
}
