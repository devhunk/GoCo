import Foundation
import GoCoMusicKit
import ImageIO
import os
import Testing

@Suite("Watch artwork requests")
struct WatchArtworkRequestTests {
    @Test func normalizesNetEaseURLsWithoutRewritingTheImagePipeline() {
        let pipeline = "imageView=1&thumbnail=800y800%7CimageView=1&image=abc=="
        for prefix in ["http:", ""] {
            let source = "  \(prefix)//p1.music.126.net/art.jpg?\(pipeline)&param=300y300\n"
            let request = WatchArtworkRequest(urlString: source, maxPixelSize: 96)
            #expect(request.remoteURL?.absoluteString == "https://p1.music.126.net/art.jpg?\(pipeline)&param=96y96")
        }
    }

    @Test func ignoresPhoneFilesAndKeepsSignedProviderURL() throws {
        let file = "file:///private/phone/cover.jpg"
        #expect(WatchArtworkRequest(urlString: file, maxPixelSize: 96).remoteURL == nil)
        let signed = try #require(URL(string: "https://cdn.example.test/cover.jpg?sig=abc%2Bde%3D&size=640"))
        let song = ProviderSong(id: 1, name: "Song", artists: "", album: "", coverURL: signed, duration: 30)
        let track = Track(id: 1, song: song, artists: [], album: AlbumRef(id: 1, name: "", picUrl: file))
        #expect(WatchArtworkRequest(track: track, maxPixelSize: 96).remoteURL == signed)
    }

    @Test func storedJPEGWinsAndCorruptFileFallsBackToHTTPS() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        let context = try #require(CGContext(data: nil, width: 384, height: 192, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(output, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(output))
        let jpeg = data as Data
        try jpeg.write(to: file)
        WatchCoverStub.state.withLock { $0 = (jpeg, []) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WatchCoverStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let request = WatchArtworkRequest(urlString: "http://cdn.example.test/art.jpg", storedFile: file, maxPixelSize: 96)
        let local = try #require(await request.image(session: session))
        #expect(max(local.width, local.height) <= 96)
        #expect(WatchCoverStub.state.withLock { $0.urls.isEmpty })

        try Data("corrupt".utf8).write(to: file, options: .atomic)
        let fallback = try #require(await request.image(session: session))
        #expect(max(fallback.width, fallback.height) <= 96)
        #expect(WatchCoverStub.state.withLock { $0.urls } == ["https://cdn.example.test/art.jpg"])
    }
}

private final class WatchCoverStub: URLProtocol {
    static let state = OSAllocatedUnfairLock(initialState: (body: Data(), urls: [String]()))
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let data = Self.state.withLock { state in
            state.urls.append(url.absoluteString)
            return state.body
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
