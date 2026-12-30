import CommonCrypto
import Foundation
import Testing

@testable import GoCoMusicKit

@Suite("P0 API and unblock regressions")
struct P0ApiUnblockRegressionTests {
    // MARK: - P0-21: BilibiliDanmakuCodec entity order and bounds

    @Test func danmakuDecodesEntitiesSafelyAndWithoutDoubleUnescaping() throws {
        let xml = """
            <i>
              <d p="1.0,1,25,16777215,1700000000,0,a,1">&#x1F600; hi</d>
              <d p="2.0,1,25,16777215,1700000000,0,b,2">&#65;</d>
              <d p="3.0,1,25,16777215,1700000000,0,c,3">&amp;#65;</d>
              <d p="4.0,1,25,16777215,1700000000,0,d,4">&#</d>
              <d p="5.0,1,25,16777215,1700000000,0,e,5">&amp;#39;ok&amp;</d>
            </i>
            """
        let parsed = try #require(BilibiliDanmakuCodec.parseXML(Data(xml.utf8)))
        #expect(
            parsed.map(\.text) == [
                "😀 hi",
                "A",
                "&#65;",
                "&#",
                "&#39;ok&",
            ])
    }

    // MARK: - P0-22: LXScriptRuntime.aesEncrypt validation

    #if canImport(JavaScriptCore)
        @Test func aesEncryptRejectsInvalidIVAndKeyLengths() {
            let plaintext = Data("hello world".utf8).base64EncodedString()
            let key16 = Data(repeating: 0x11, count: kCCKeySizeAES128).base64EncodedString()
            let key24 = Data(repeating: 0x22, count: kCCKeySizeAES192).base64EncodedString()
            let key32 = Data(repeating: 0x33, count: kCCKeySizeAES256).base64EncodedString()
            let badKey = Data(repeating: 0x44, count: 5).base64EncodedString()
            let shortIV = Data(repeating: 0x01, count: 4).base64EncodedString()
            let longIV = Data(repeating: 0x01, count: 20).base64EncodedString()
            let validIV = Data(repeating: 0x02, count: kCCBlockSizeAES128).base64EncodedString()
            let zeroIV = Data(count: kCCBlockSizeAES128).base64EncodedString()

            #expect(
                LXScriptRuntime.aesEncrypt(
                    data: plaintext, key: key16, iv: shortIV, mode: "aes-128-cbc") == nil)
            #expect(
                LXScriptRuntime.aesEncrypt(
                    data: plaintext, key: key16, iv: longIV, mode: "aes-128-cbc") == nil)
            #expect(
                LXScriptRuntime.aesEncrypt(
                    data: plaintext, key: key16, iv: "not-base64!!!", mode: "aes-128-cbc") == nil)
            #expect(
                LXScriptRuntime.aesEncrypt(
                    data: plaintext, key: badKey, iv: validIV, mode: "aes-128-cbc") == nil)
            #expect(
                LXScriptRuntime.aesEncrypt(
                    data: plaintext, key: badKey, iv: "", mode: "aes-128-ecb") == nil)

            let withEmptyIV = LXScriptRuntime.aesEncrypt(
                data: plaintext, key: key16, iv: "", mode: "aes-128-cbc")
            let withZeroIV = LXScriptRuntime.aesEncrypt(
                data: plaintext, key: key16, iv: zeroIV, mode: "aes-128-cbc")
            #expect(withEmptyIV != nil)
            #expect(withEmptyIV == withZeroIV)
            #expect(
                LXScriptRuntime.aesEncrypt(
                    data: plaintext, key: key16, iv: validIV, mode: "aes-128-cbc") != nil)
            #expect(
                LXScriptRuntime.aesEncrypt(
                    data: plaintext, key: key24, iv: validIV, mode: "aes-192-cbc") != nil)
            #expect(
                LXScriptRuntime.aesEncrypt(
                    data: plaintext, key: key32, iv: validIV, mode: "aes-256-cbc") != nil)
            #expect(
                LXScriptRuntime.aesEncrypt(
                    data: Data(repeating: 0x41, count: kCCBlockSizeAES128).base64EncodedString(),
                    key: key16, iv: shortIV, mode: "aes-128-ecb") != nil)
        }

        // MARK: - P0-23: CustomUnblockSource SSRF guard

        @Test func customUnblockSourceRejectsPrivateAndNonHTTPURLs() async {
            let invalidMessage = String(localized: "返回的播放地址无效")
            for address in [
                "http://127.0.0.1/a.mp3",
                "https://localhost/a.mp3",
                "http://169.254.169.254/latest/meta-data",
                "http://[::1]/a.mp3",
                "file:///etc/passwd",
            ] {
                do {
                    _ = try await CustomUnblockSource.stream(address, durationMS: 180_000)
                    Issue.record("Expected stream rejection for \(address)")
                } catch UnblockMiss.noStream(let message) {
                    #expect(message == invalidMessage)
                } catch {
                    Issue.record("Unexpected error for \(address): \(error)")
                }

                if let url = URL(string: address) {
                    do {
                        _ = try await CustomUnblockSource.downloadProbe(url)
                        Issue.record("Expected downloadProbe rejection for \(address)")
                    } catch UnblockMiss.noStream(let message) {
                        #expect(message == invalidMessage)
                    } catch {
                        Issue.record("Unexpected downloadProbe error for \(address): \(error)")
                    }
                }
            }
        }

        // MARK: - P0-24: LXScriptRuntime runaway JS loop does not deadlock

        @Test func runawayLoadCanBeCancelledAndTaintsRuntime() async {
            let runtime = LXScriptRuntime(name: "runaway-load")
            let clock = ContinuousClock()
            let start = clock.now
            let task = Task {
                try await runtime.load(script: "while (true) {}", info: [:])
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
            task.cancel()
            do {
                _ = try await task.value
                Issue.record("Expected CancellationError")
            } catch is CancellationError {
                // Expected fast cancellation off the blocked JS queue.
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
            #expect(clock.now - start < .seconds(15))

            do {
                _ = try await runtime.musicURL(
                    platform: "wy", quality: "128k", musicInfo: ["songmid": "1"])
                Issue.record("Expected RuntimeError.notLoaded after cancelled load")
            } catch LXScriptRuntime.RuntimeError.notLoaded {
                // Expected.
            } catch {
                Issue.record("Unexpected error after cancelled load: \(error)")
            }
        }

        @Test func runawayMusicURLCanBeCancelledAndClosedImmediately() async throws {
            let script = """
                const { EVENT_NAMES, on, send } = globalThis.lx
                on(EVENT_NAMES.request, () => { while (true) {} })
                send(EVENT_NAMES.inited, {
                  sources: {
                    wy: { name: 'wy', type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
                  },
                })
                """
            let runtime = LXScriptRuntime(name: "runaway-call")
            _ = try await runtime.load(script: script, info: [:])
            let clock = ContinuousClock()
            let start = clock.now
            let task = Task {
                try await runtime.musicURL(
                    platform: "wy", quality: "128k", musicInfo: ["songmid": "1"])
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
            task.cancel()
            do {
                _ = try await task.value
                Issue.record("Expected CancellationError")
            } catch is CancellationError {
                // Expected fast cancellation off the blocked JS queue.
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
            runtime.close()
            #expect(clock.now - start < .seconds(15))
            do {
                _ = try await runtime.musicURL(
                    platform: "wy", quality: "128k", musicInfo: ["songmid": "1"])
                Issue.record("Expected RuntimeError.notLoaded after close")
            } catch LXScriptRuntime.RuntimeError.notLoaded {
                // Expected.
            } catch {
                Issue.record("Unexpected error after close: \(error)")
            }
        }
    #endif

    // MARK: - P0-25: playCount clamping avoids watchOS arm64_32 traps

    @Test func playCountClampsHugeNegativeAndFractionalValues() throws {
        let decoder = JSONDecoder()

        let hugeSummary = try decoder.decode(
            PlaylistSummary.self,
            from: Data(#"{"id":1,"name":"Huge","playCount":1e20}"#.utf8)
        )
        #expect(hugeSummary.playCount == Int.max)

        let lowercaseHugeSummary = try decoder.decode(
            PlaylistSummary.self,
            from: Data(#"{"id":2,"name":"HugeLower","playcount":1e20}"#.utf8)
        )
        #expect(lowercaseHugeSummary.playCount == Int.max)

        let negativeSummary = try decoder.decode(
            PlaylistSummary.self,
            from: Data(#"{"id":3,"name":"Neg","playCount":-42}"#.utf8)
        )
        #expect(negativeSummary.playCount == 0)

        let hugeDetail = try decoder.decode(
            PlaylistDetail.self,
            from: Data(#"{"id":4,"name":"DetailHuge","playCount":1e20}"#.utf8)
        )
        #expect(hugeDetail.playCount == Int.max)

        let negativeDetail = try decoder.decode(
            PlaylistDetail.self,
            from: Data(#"{"id":5,"name":"DetailNeg","playCount":-1}"#.utf8)
        )
        #expect(negativeDetail.playCount == 0)

        let hugeToplist = try decoder.decode(
            ToplistItem.self,
            from: Data(#"{"id":6,"name":"TopHuge","playCount":1e20}"#.utf8)
        )
        #expect(hugeToplist.playCount == Int.max)

        let largeValidToplist = try decoder.decode(
            ToplistItem.self,
            from: Data(#"{"id":7,"name":"TopLarge","playCount":3000000000.9}"#.utf8)
        )
        #if arch(arm64_32) || arch(i386) || arch(arm)
            #expect(largeValidToplist.playCount == Int.max)
        #else
            #expect(largeValidToplist.playCount == 3_000_000_000)
        #endif
    }

    // MARK: - P0-26: NeteaseClient.weapi URL encoding

    @Test func weapiURLEncodesSpecialCSRFAndPreservesExistingQuery() throws {
        let csrf = "a b&c=d#e%f+g?h"
        let url = try NeteaseClient.weapiURL(path: "/v1/resource?foo=bar", csrf: csrf)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https")
        #expect(components.host == "music.163.com")
        #expect(components.path == "/weapi/v1/resource")
        let items = components.queryItems ?? []
        #expect(items.first(where: { $0.name == "foo" })?.value == "bar")
        #expect(items.first(where: { $0.name == "csrf_token" })?.value == csrf)

        let withoutCSRF = try NeteaseClient.weapiURL(path: "/v1/resource", csrf: "")
        #expect(withoutCSRF.absoluteString == "https://music.163.com/weapi/v1/resource")

        let injected = try NeteaseClient.weapiURL(
            path: "/v1/resource", csrf: "tok en&inject=1#frag")
        let injectedComponents = try #require(
            URLComponents(url: injected, resolvingAgainstBaseURL: false))
        #expect(injectedComponents.fragment == nil)
        #expect(injectedComponents.queryItems?.contains(where: { $0.name == "inject" }) == false)
        #expect(
            injectedComponents.queryItems?.first(where: { $0.name == "csrf_token" })?.value
                == "tok en&inject=1#frag")
    }
}
