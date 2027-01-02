#if canImport(JavaScriptCore)
import Foundation
import JavaScriptCore
import Testing
@testable import GoCoMusicKit

@Suite("Plugin & CustomSource security")
struct PluginSecurityTests {
    private func makeManifest(hosts: [String] = ["*.example.com", "api.example.com", "cdn.other.test"]) -> PluginManifest {
        PluginManifest(
            coda: 1,
            id: "security-test",
            name: .init("Security Test"),
            version: "1.0.0",
            author: nil,
            description: nil,
            main: "index.js",
            host: nil,
            locales: nil,
            assets: nil,
            permissions: ["net", "ui.web"],
            hosts: hosts,
            secrets: [],
            sources: [
                .init(id: "sec-src", name: .init("Sec"), shortName: nil, mark: nil, requires: ["search@1"], enableNotice: nil)
            ],
            legacy: nil,
            updateURL: nil,
            repository: nil,
            bugs: nil
        )
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoCoSecTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeZip(entries: [(name: String, method: UInt16, data: Data, declaredSize: UInt32, crc: UInt32)]) -> Data {
        var local = Data()
        var central = Data()
        func le<T: FixedWidthInteger>(_ v: T) -> Data {
            var x = v.littleEndian
            return withUnsafeBytes(of: &x) { Data($0) }
        }
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let offset = UInt32(local.count)
            local.append(le(0x0403_4b50 as UInt32))
            local.append(le(UInt16(20)))
            local.append(le(UInt16(0)))
            local.append(le(entry.method))
            local.append(le(UInt16(0)))
            local.append(le(UInt16(0)))
            local.append(le(entry.crc))
            local.append(le(UInt32(entry.data.count)))
            local.append(le(entry.declaredSize))
            local.append(le(UInt16(nameData.count)))
            local.append(le(UInt16(0)))
            local.append(nameData)
            local.append(entry.data)

            central.append(le(0x0201_4b50 as UInt32))
            central.append(le(UInt16(20)))
            central.append(le(UInt16(20)))
            central.append(le(UInt16(0)))
            central.append(le(entry.method))
            central.append(le(UInt16(0)))
            central.append(le(UInt16(0)))
            central.append(le(entry.crc))
            central.append(le(UInt32(entry.data.count)))
            central.append(le(entry.declaredSize))
            central.append(le(UInt16(nameData.count)))
            central.append(le(UInt16(0)))
            central.append(le(UInt16(0)))
            central.append(le(UInt16(0)))
            central.append(le(UInt16(0)))
            central.append(le(UInt32(0)))
            central.append(le(offset))
            central.append(nameData)
        }
        let centralOffset = UInt32(local.count)
        var out = local
        out.append(central)
        out.append(le(0x0605_4b50 as UInt32))
        out.append(le(UInt16(0)))
        out.append(le(UInt16(0)))
        out.append(le(UInt16(entries.count)))
        out.append(le(UInt16(entries.count)))
        out.append(le(UInt32(central.count)))
        out.append(le(centralOffset))
        out.append(le(UInt16(0)))
        return out
    }

    @Test func redirectSanitizationValidatesAllowlistAndCookies() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest = makeManifest()
        let jar = PluginCookieJar(directory: dir)
        jar.set(name: "sid", value: "target-token", domain: "cdn.other.test", path: "/")

        let origin = try #require(URL(string: "https://api.example.com/upload"))
        let sameHost = try #require(URL(string: "https://api.example.com/next"))
        let crossHost = try #require(URL(string: "https://cdn.other.test/put"))
        let schemeDowngrade = try #require(URL(string: "http://api.example.com/put"))
        let evilHost = try #require(URL(string: "https://evil.test/steal"))
        let fileTarget = try #require(URL(string: "file:///etc/passwd"))

        func req(_ url: URL) -> URLRequest {
            var r = URLRequest(url: url)
            r.setValue("secret=1", forHTTPHeaderField: "Cookie")
            r.setValue("Bearer topsecret", forHTTPHeaderField: "Authorization")
            return r
        }

        let allows: (URL) -> Bool = { $0.host.map(manifest.allows(host:)) ?? false }

        // Disallowed host & scheme rejected
        #expect(PluginRuntime.sanitizedRedirectRequest(originalURL: origin, newRequest: req(evilHost), allows: allows, cookieHeader: { jar.header(for: $0) }) == nil)
        #expect(PluginRuntime.sanitizedRedirectRequest(originalURL: origin, newRequest: req(fileTarget), allows: allows, cookieHeader: { jar.header(for: $0) }) == nil)

        // Same host & scheme preserves headers
        let preserved = try #require(PluginRuntime.sanitizedRedirectRequest(originalURL: origin, newRequest: req(sameHost), allows: allows, cookieHeader: nil))
        #expect(preserved.value(forHTTPHeaderField: "Cookie") == "secret=1")
        #expect(preserved.value(forHTTPHeaderField: "Authorization") == "Bearer topsecret")

        // Cross host with useCookies = true strips Authorization and recomputes Cookie from jar
        let recomputed = try #require(PluginRuntime.sanitizedRedirectRequest(originalURL: origin, newRequest: req(crossHost), allows: allows, cookieHeader: { jar.header(for: $0) }))
        #expect(recomputed.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(recomputed.value(forHTTPHeaderField: "Cookie") == "sid=target-token")

        // Cross host with useCookies = false strips both headers
        let stripped = try #require(PluginRuntime.sanitizedRedirectRequest(originalURL: origin, newRequest: req(crossHost), allows: allows, cookieHeader: nil))
        #expect(stripped.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(stripped.value(forHTTPHeaderField: "Cookie") == nil)

        // Scheme change strips both headers
        let downgraded = try #require(PluginRuntime.sanitizedRedirectRequest(originalURL: origin, newRequest: req(schemeDowngrade), allows: allows, cookieHeader: nil))
        #expect(downgraded.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(downgraded.value(forHTTPHeaderField: "Cookie") == nil)

        // UploadProgress delegate completionHandler path
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: origin)
        let response = try #require(HTTPURLResponse(url: origin, statusCode: 302, httpVersion: nil, headerFields: nil))
        let progress = PluginRuntime.UploadProgress(allows: allows, cookieHeader: { jar.header(for: $0) }) { _, _ in }

        var blockedResult: URLRequest? = req(evilHost)
        progress.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: req(evilHost)) { blockedResult = $0 }
        #expect(blockedResult == nil)

        var allowedResult: URLRequest?
        progress.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: req(crossHost)) { allowedResult = $0 }
        #expect(allowedResult?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(allowedResult?.value(forHTTPHeaderField: "Cookie") == "sid=target-token")
    }

    @Test func redirectControlEnforcesAllowlistModesAndHeaders() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest = makeManifest()
        let jar = PluginCookieJar(directory: dir)
        jar.set(name: "k", value: "v2", domain: "cdn.other.test", path: "/")

        let origin = try #require(URL(string: "https://api.example.com/a"))
        let crossHost = try #require(URL(string: "https://cdn.other.test/b"))
        let evil = try #require(URL(string: "https://evil.test/c"))
        let response = try #require(HTTPURLResponse(url: origin, statusCode: 307, httpVersion: nil, headerFields: nil))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: origin)
        let allows: (URL) -> Bool = { $0.host.map(manifest.allows(host:)) ?? false }

        var crossReq = URLRequest(url: crossHost)
        crossReq.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        crossReq.setValue("old=1", forHTTPHeaderField: "Cookie")

        let follow = PluginRuntime.RedirectControl(mode: .follow, allows: allows, cookieHeader: { jar.header(for: $0) })
        let next = await follow.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: crossReq)
        #expect(follow.redirected == true)
        #expect(next?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(next?.value(forHTTPHeaderField: "Cookie") == "k=v2")

        let blocked = await follow.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: evil))
        #expect(blocked == nil)

        let errorMode = PluginRuntime.RedirectControl(mode: .error, allows: allows)
        let errNext = await errorMode.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: crossReq)
        #expect(errNext == nil)
        #expect(errorMode.refused == true)
    }

    @Test func webSessionValidatesStartURLAndFinishPrefixes() throws {
        let manifest = makeManifest()
        let allowed = try #require(URL(string: "https://api.example.com/login"))
        let httpStart = try #require(URL(string: "http://api.example.com/login"))
        let evilStart = try #require(URL(string: "https://evil.test/login"))
        let httpFooStart = try #require(URL(string: "httpfoo://api.example.com/login"))

        try PluginRuntime.validateWebSession(
            url: allowed,
            finishURLPrefixes: ["https://sub.example.com/done", "myapp://oauth/callback"],
            manifest: manifest
        )
        #expect(throws: (any Error).self) {
            try PluginRuntime.validateWebSession(url: httpStart, finishURLPrefixes: [], manifest: manifest)
        }
        #expect(throws: (any Error).self) {
            try PluginRuntime.validateWebSession(url: httpFooStart, finishURLPrefixes: [], manifest: manifest)
        }
        #expect(throws: (any Error).self) {
            try PluginRuntime.validateWebSession(url: evilStart, finishURLPrefixes: [], manifest: manifest)
        }
        for badPrefix in [
            "http://api.example.com/done",
            "https://evil.test/done",
            "javascript:alert(1)",
            "file:///tmp/x",
            "data:text/html,hi",
            "/relative/path",
            "",
            "http://127.0.0.1.evil.com/callback",
            "http://localhost.evil.com/callback",
            "http://127.0.0.2/callback",
            "http://192.168.1.1/callback",
            "http://user@127.0.0.1/callback",
        ] {
            #expect(throws: (any Error).self) {
                try PluginRuntime.validateWebSession(url: allowed, finishURLPrefixes: [badPrefix], manifest: manifest)
            }
        }
        let loopbackStart = try #require(URL(string: "http://127.0.0.1:8888/login"))
        #expect(throws: (any Error).self) {
            try PluginRuntime.validateWebSession(url: loopbackStart, finishURLPrefixes: [], manifest: manifest)
        }
        try PluginRuntime.validateWebSession(
            url: allowed,
            finishURLPrefixes: [
                "http://127.0.0.1:8888/callback",
                "http://127.0.0.1/callback",
                "http://127.0.0.1:",
                "http://[::1]:8888/callback",
                "http://localhost:8888/callback",
            ],
            manifest: manifest
        )
    }

    @Test func webSessionMatchesFinishURLWithoutHostOrPortSpoofing() throws {
        let start = try #require(URL(string: "https://api.example.com/login"))
        let request = PluginWebSessionRequest(
            url: start,
            finishURLPrefixes: [
                "http://127.0.0.1:8888/callback",
                "http://127.0.0.1:",
                "http://[::1]:8888/callback",
                "myapp://oauth/callback",
            ]
        )
        #expect(request.matchesFinishURL(try #require(URL(string: "http://127.0.0.1:8888/callback?code=abc"))))
        #expect(request.matchesFinishURL(try #require(URL(string: "http://127.0.0.1:54321/callback"))))
        #expect(request.matchesFinishURL(try #require(URL(string: "http://[::1]:8888/callback?code=abc"))))
        #expect(request.matchesFinishURL(try #require(URL(string: "myapp://oauth/callback?code=xyz"))))

        let hostPrefixRequest = PluginWebSessionRequest(url: start, finishURLPrefixes: ["http://127.0.0.1"])
        #expect(!hostPrefixRequest.matchesFinishURL(try #require(URL(string: "http://127.0.0.1.evil.com/callback"))))

        let portPrefixRequest = PluginWebSessionRequest(url: start, finishURLPrefixes: ["http://127.0.0.1:8888"])
        #expect(!portPrefixRequest.matchesFinishURL(try #require(URL(string: "http://127.0.0.1:88880/callback"))))
        #expect(portPrefixRequest.matchesFinishURL(try #require(URL(string: "http://127.0.0.1:8888/callback"))))
    }

    @Test func multipartSanitizesControlAndQuoteCharacters() throws {
        let context = try #require(JSContext())
        let fields = try #require(context.evaluateScript("""
        [{
          name: 'file"\\r\\nX-Injected: 1\\\\',
          filename: 'a"b\\r\\nc\\\\d.mp3',
          contentType: 'audio/mpeg\\r\\nEvil: yes',
          value: 'hello'
        }]
        """))
        let (body, _) = try PluginRuntime.multipart(fields)
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains("name=\"fileX-Injected: 1\""))
        #expect(text.contains("filename=\"abcd.mp3\""))
        #expect(text.contains("Content-Type: audio/mpegEvil: yes\r\n"))
        #expect(!text.contains("\r\nEvil: yes"))
        #expect(!text.contains("\r\nX-Injected"))

        let emptyName = try #require(context.evaluateScript("[{ name: '\"\\\\\\r\\n', value: 'x' }]"))
        #expect(throws: (any Error).self) { _ = try PluginRuntime.multipart(emptyName) }
    }

    @Test func cookieJarMatchesPathBoundariesPerRFC6265() throws {
        func cookie(domain: String = "example.com", path: String, secure: Bool = false) throws -> HTTPCookie {
            var props: [HTTPCookiePropertyKey: Any] = [.name: "sid", .value: "1", .domain: domain, .path: path]
            if secure { props[.secure] = "TRUE" }
            return try #require(HTTPCookie(properties: props))
        }

        let api = try cookie(path: "/api")
        #expect(PluginCookieJar.matches(api, try #require(URL(string: "https://example.com/api"))))
        #expect(PluginCookieJar.matches(api, try #require(URL(string: "https://example.com/api/songs"))))
        #expect(!PluginCookieJar.matches(api, try #require(URL(string: "https://example.com/api2"))))
        #expect(!PluginCookieJar.matches(api, try #require(URL(string: "https://example.com/apiv2/songs"))))

        let apiSlash = try cookie(path: "/api/")
        #expect(PluginCookieJar.matches(apiSlash, try #require(URL(string: "https://example.com/api/"))))
        #expect(PluginCookieJar.matches(apiSlash, try #require(URL(string: "https://example.com/api/songs"))))
        #expect(!PluginCookieJar.matches(apiSlash, try #require(URL(string: "https://example.com/api"))))

        let root = try cookie(path: "/")
        #expect(PluginCookieJar.matches(root, try #require(URL(string: "https://example.com/"))))
        #expect(PluginCookieJar.matches(root, try #require(URL(string: "https://example.com/anything"))))
        #expect(!PluginCookieJar.matches(root, try #require(URL(string: "https://evil-example.com/"))))

        let secure = try cookie(path: "/", secure: true)
        #expect(!PluginCookieJar.matches(secure, try #require(URL(string: "http://example.com/"))))
        #expect(PluginCookieJar.matches(secure, try #require(URL(string: "https://example.com/"))))
    }

    @Test func archiveRejectsDotfilesControlCharsAndBombs() throws {
        let out = try tempDir()
        defer { try? FileManager.default.removeItem(at: out) }

        for badName in [
            ".hidden",
            "sub/.hidden",
            "./index.js",
            "../index.js",
            "sub/../index.js",
            ".top/plugin.json",
            "bad\0name.js",
            "bad\rname.js",
            "bad\nname.js",
            "bad\r\nname.js",
            "bad\\name.js",
        ] {
            let payload = Data("x".utf8)
            let zip = makeZip(entries: [(badName, 0, payload, UInt32(payload.count), PluginArchive.crc32(payload))])
            #expect(throws: PluginArchive.Failure.self) {
                try PluginArchive.extract(zip, to: out)
            }
            #expect(throws: PluginArchive.Failure.self) {
                try PluginArchive.write([badName: payload], to: out)
            }
            #expect(!PluginArchive.isSafeRelativePath(badName))
        }

        // Declared size above sizeLimit rejected before inflating
        let small = Data("abc".utf8)
        let oversized = makeZip(entries: [(
            "index.js", 8, small, UInt32(PluginArchive.sizeLimit + 1), PluginArchive.crc32(small)
        )])
        #expect(throws: PluginArchive.Failure.self) {
            try PluginArchive.extract(oversized, to: out)
        }

        // Zip bomb: raw deflate expands to 128 KiB while declared size is 16 bytes
        let inflatedBomb = Data(repeating: 0x41, count: 128 * 1024)
        let deflatedBomb = try PluginCrypto.deflate(inflatedBomb, format: "raw")
        let bombZip = makeZip(entries: [(
            "index.js", 8, deflatedBomb, 16, PluginArchive.crc32(inflatedBomb)
        )])
        #expect(throws: PluginArchive.Failure.self) {
            try PluginArchive.extract(bombZip, to: out)
        }

        // Explicit maxOutputBytes cap on PluginCrypto.inflate
        let sample = Data(repeating: 0x42, count: 1024)
        let compressed = try PluginCrypto.deflate(sample, format: "zlib")
        #expect(try PluginCrypto.inflate(compressed, format: "zlib", maxOutputBytes: 1024) == sample)
        #expect(throws: PluginCrypto.Failure.self) {
            _ = try PluginCrypto.inflate(compressed, format: "zlib", maxOutputBytes: 1023)
        }

        // packageScript rejects unsafe paths
        let pkg = try tempDir()
        defer { try? FileManager.default.removeItem(at: pkg) }
        try Data("ok".utf8).write(to: pkg.appendingPathComponent("ok.js"))
        let runtime = PluginRuntime(manifest: makeManifest(), directory: pkg, dataDirectory: out, legacyKeys: [])
        #expect(try runtime.packageScript("ok.js") == "ok")
        for bad in [".hidden.js", "./ok.js", "../ok.js", "a\r.js", "a\n.js", "a\0.js", "/ok.js"] {
            #expect(throws: (any Error).self) { _ = try runtime.packageScript(bad) }
        }
    }

    @Test func qqMusicLyricDecoderEnforces4MiBCap() throws {
        let exact = Data(repeating: 0x61, count: 4 * 1024 * 1024)
        let exactZlib = try PluginCrypto.deflate(exact, format: "zlib")
        #expect(QQMusicLyricDecoder.decompressZlib(exactZlib)?.count == 4 * 1024 * 1024)

        let over = Data(repeating: 0x61, count: 4 * 1024 * 1024 + 1)
        let overZlib = try PluginCrypto.deflate(over, format: "zlib")
        #expect(QQMusicLyricDecoder.decompressZlib(overZlib) == nil)
        #expect(QQMusicLyricDecoder.decompressZlib(exactZlib, maxOutputBytes: -1) == nil)
    }

    @Test func externalURLGuardBlocksSSRFAndStripsCrossHostHeaders() throws {
        for allowed in [
            "https://api.example.com/song",
            "http://8.8.8.8/song",
            "https://172.15.255.255/a",
            "https://172.32.0.1/a",
        ] {
            let url = try #require(URL(string: allowed))
            #expect(ExternalURLGuard.isAllowed(url))
        }

        for blocked in [
            "file:///etc/passwd",
            "ftp://example.com/file",
            "data:text/plain,hi",
            "http://localhost/admin",
            "http://localhost./admin",
            "http://sub.localhost/admin",
            "http://printer.local/status",
            "http://foo.local./status",
            "http://127.0.0.1/a",
            "http://127.255.255.254/a",
            "http://127.1/a",
            "http://2130706433/a",
            "http://0x7f000001/a",
            "http://0.0.0.0/a",
            "http://10.0.0.1/a",
            "http://172.16.0.1/a",
            "http://172.31.255.255/a",
            "http://192.168.1.1/a",
            "http://169.254.169.254/latest/meta-data/",
            "http://[::1]/a",
            "http://[::]/a",
            "http://[fe80::1]/a",
            "http://[fe80::1%25en0]/a",
            "http://[fc00::1]/a",
            "http://[fd12::1]/a",
            "http://[::ffff:127.0.0.1]/a",
            "http://[::ffff:169.254.169.254]/a",
        ] {
            let url = try #require(URL(string: blocked), "Failed to parse \(blocked)")
            #expect(!ExternalURLGuard.isAllowed(url), "Expected blocked: \(blocked)")
        }

        let origin = try #require(URL(string: "https://a.example.com/1"))
        var cross = URLRequest(url: try #require(URL(string: "https://b.example.com/2")))
        cross.setValue("sid=1", forHTTPHeaderField: "Cookie")
        cross.setValue("Bearer x", forHTTPHeaderField: "Authorization")
        let next = try #require(ExternalURLGuard.sanitizedRedirect(originalURL: origin, newRequest: cross))
        #expect(next.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(next.value(forHTTPHeaderField: "Authorization") == nil)

        // Strict HTTPS mode (Qishui) rejects HTTP redirect
        let httpTarget = URLRequest(url: try #require(URL(string: "http://b.example.com/2")))
        #expect(ExternalURLGuard.sanitizedRedirect(originalURL: origin, newRequest: httpTarget, allowedSchemes: ["https"]) == nil)
    }

    @Test @MainActor func customSourceImportOnlineRequiresHTTPS() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cs-https-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = CustomSourceStore(fileURL: file)
        for bad in ["http://example.com/source.js", "file:///tmp/source.js", "https:///nohost.js", "ftp://example.com/source.js"] {
            do {
                _ = try await store.importOnline(bad)
                Issue.record("Expected invalidURL for \(bad)")
            } catch CustomSourceStore.ImportError.invalidURL {
                // expected
            }
        }
    }

    @Test func qishuiCachePruningKeepsNewestAndCurrent() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let now = Date()
        func create(_ name: String, offset: TimeInterval) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(offset)], ofItemAtPath: url.path)
            return url
        }
        let oldest = try create("old1.m4a", offset: -400)
        let old2 = try create("old2.m4a", offset: -300)
        let keep1 = try create("keep1.m4a", offset: -200)
        let keep2 = try create("keep2.m4a", offset: -100)
        let current = try create("current.m4a", offset: -500)
        let nonAudio = try create("tmp-encrypted", offset: -600)

        PluginPlatformAdapter.pruneQishuiCache(in: dir, keeping: current, maxOthers: 2)
        #expect(fm.fileExists(atPath: current.path))
        #expect(fm.fileExists(atPath: keep1.path))
        #expect(fm.fileExists(atPath: keep2.path))
        #expect(fm.fileExists(atPath: nonAudio.path))
        #expect(!fm.fileExists(atPath: oldest.path))
        #expect(!fm.fileExists(atPath: old2.path))
    }
}
#endif
