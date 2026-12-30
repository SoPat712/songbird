import Foundation
import Synchronization
import Testing

#if canImport(DesignSystem)
import CoreGraphics
import ImageIO
@testable import DesignSystem

struct ArtworkAuthorizationTests {
    @Test(arguments: [
        "https://music.example/jellyfin/allstarr/v1/mixes/rotation/cover",
        "https://music.example/allstarr/v1/releases/release/cover",
        "https://music.example/allstarr/v1/providers/source/icon",
        "https://MUSIC.example:443/allstarr/v1/mixes/rotation/cover",
        "https://music.example/Items/album/Images/Primary",
        "https://music.example/Items/ext-allstarr-song-recording/Images/Primary?tag=art",
        "https://music.example/allstarr/v10/mixes/rotation/cover",
    ])
    func authorizesEveryImageOnTheServer(address: String) throws {
        let authorization = ArtworkAuthorization(
            serverURL: URL(string: "https://music.example/jellyfin/")!, headers: ["Authorization": "listener"]
        )
        #expect(authorization.authorizer(try #require(URL(string: address))) == ["Authorization": "listener"])
    }

    @Test(arguments: [
        "https://cdn.example/allstarr/v1/mixes/rotation/cover",
        "https://music.example.evil.test/allstarr/v1/mixes/rotation/cover",
        "https://music.example:8443/allstarr/v1/mixes/rotation/cover",
        "http://music.example/allstarr/v1/mixes/rotation/cover",
        "https://cdn.example/Items/album/Images/Primary",
        "https://music.example:8443/Items/album/Images/Primary",
    ])
    func omitsHeadersForOtherOrigins(address: String) throws {
        let authorization = ArtworkAuthorization(
            serverURL: URL(string: "https://music.example/jellyfin/")!, headers: ["Authorization": "listener"]
        )
        #expect(authorization.authorizer(try #require(URL(string: address))) == nil)
    }

    @Test func explicitServerPortMustMatch() {
        let authorization = ArtworkAuthorization(
            serverURL: URL(string: "https://music.example:8443/jellyfin/")!, headers: ["Authorization": "listener"]
        )
        #expect(
            authorization.headers(for: URL(string: "https://music.example:8443/allstarr/v1/mixes/rotation/cover")!)
                != nil)
        #expect(
            authorization.headers(for: URL(string: "https://music.example/allstarr/v1/mixes/rotation/cover")!) == nil)
    }

    @Test func requestsCarryHeadersOnlyForTheServersOrigin() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        let cache = ArtworkDiskCache(directory: nil, session: server.session)
        let authorization = server.authorization("listener")
        let urls = [
            server.url("/allstarr/v1/mixes/rotation/cover"),
            server.url("/allstarr/v1/releases/release/cover"),
            server.url("/allstarr/v1/providers/source/icon"),
            server.url("/Items/album/Images/Primary"),
            server.url("/allstarr/v1/mixes/rotation/cover", host: server.cdnHost),
            server.url("/allstarr/v1/mixes/rotation/cover", port: 8443),
        ]
        for url in urls {
            #expect(try await cache.data(for: url, authorizer: authorization.authorizer) == ArtworkTestServer.imageData)
        }
        #expect(server.requests.count == urls.count)
        for request in server.requests {
            let url = try #require(request.url)
            #expect(
                request.value(forHTTPHeaderField: "Authorization") == authorization.headers(for: url)?["Authorization"])
        }
    }

    @MainActor
    @Test func failedArtworkRetriesAfterAccountChanges() async throws {
        let server = ArtworkTestServer { request in
            request.value(forHTTPHeaderField: "Authorization") == "listener" ? .image : .init(status: 401, data: Data())
        }
        defer { server.close() }
        let pipeline = ArtworkPipeline(disk: ArtworkDiskCache(directory: nil, session: server.session))
        let url = server.url("/allstarr/v1/mixes/rotation/cover")
        let before = ArtworkImageRequest(
            url: url, size: CGSize(width: 64, height: 64), scale: 1,
            authorizationRevision: pipeline.requestRevision(for: url)
        )
        await #expect(throws: URLError(.badServerResponse)) {
            _ = try await pipeline.image(for: url, pixelSize: 64)
        }

        pipeline.authorizer = server.authorization("listener").authorizer
        let after = ArtworkImageRequest(
            url: url, size: CGSize(width: 64, height: 64), scale: 1,
            authorizationRevision: pipeline.requestRevision(for: url)
        )
        #expect(before != after)
        #expect(
            pipeline.requestRevision(for: server.url("/Items/album/Images/Primary"))
                == pipeline.requestRevision(for: url))
        #expect(pipeline.requestRevision(for: server.url("/Items/album/Images/Primary", host: server.cdnHost)) == 0)
        let image = try await pipeline.image(for: url, pixelSize: 64)
        #expect(image.image.width == 1)
        #expect(server.requests.count == 2)
        #expect(server.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(server.requests.last?.value(forHTTPHeaderField: "Authorization") == "listener")
    }

    /// allstarr serves a ListenBrainz recording's art only to its listener until it has stored that art.
    @MainActor
    @Test func recordingOnlySongArtLoadsWithTheListenersToken() async throws {
        let server = ArtworkTestServer { request in
            request.value(forHTTPHeaderField: "Authorization") == "listener" ? .image : .init(status: 404, data: Data())
        }
        defer { server.close() }
        let pipeline = ArtworkPipeline(disk: ArtworkDiskCache(directory: nil, session: server.session))
        pipeline.authorizer = server.authorization("listener").authorizer
        let url = server.url("/Items/ext-allstarr-song-recording/Images/Primary")
        #expect(try await pipeline.image(for: url, pixelSize: 64).image.width == 1)
        #expect(server.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == ["listener"])
    }

    @MainActor
    @Test func accountSwitchAndSignOutReplaceRequestHeaders() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        let pipeline = ArtworkPipeline(disk: ArtworkDiskCache(directory: nil, session: server.session))
        pipeline.authorizer = server.authorization("first-listener").authorizer
        _ = try await pipeline.image(for: server.url("/allstarr/v1/mixes/first/cover"), pixelSize: 64)
        pipeline.authorizer = server.authorization("second-listener").authorizer
        _ = try await pipeline.image(for: server.url("/allstarr/v1/mixes/second/cover"), pixelSize: 64)
        pipeline.authorizer = nil
        _ = try await pipeline.image(for: server.url("/allstarr/v1/mixes/signed-out/cover"), pixelSize: 64)
        #expect(
            server.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == [
                "first-listener", "second-listener", nil,
            ])
    }

    /// A page opened from a cover's tile has its colors and a picture at once, whatever size the tile's was.
    @MainActor
    @Test func aCoverInMemoryServesAnotherSizeWithoutLoading() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        let pipeline = ArtworkPipeline(disk: ArtworkDiskCache(directory: nil, session: server.session))
        let url = server.url("/allstarr/v1/releases/release/cover")
        #expect(pipeline.knownPalette(for: url) == nil && pipeline.decodedImage(of: url, near: 384) == nil)

        let tile = try await pipeline.image(for: url, pixelSize: 512)
        #expect(pipeline.cachedPalette(for: url) == nil)
        #expect(pipeline.decodedImage(of: url, near: 384) === tile)
        #expect(pipeline.knownPalette(for: url) != nil)
        // Sampled once, and what the page's own load then finds.
        #expect(pipeline.cachedPalette(for: url) != nil)
        #expect(pipeline.decodedImage(of: server.url("/allstarr/v1/releases/other/cover"), near: 384) == nil)
        #expect(server.requests.count == 1)
    }

    @Test func diskCachePersistsOnlyImageBytesUnderTheURLKey() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        let url = server.url("/allstarr/v1/releases/release/cover")
        let first = ArtworkDiskCache(directory: server.directory, session: server.session)
        #expect(
            try await first.data(
                for: url, authorizer: server.authorization("first-listener").authorizer, authorizationRevision: 1)
                == ArtworkTestServer.imageData)
        let second = ArtworkDiskCache(directory: server.directory, session: server.session)
        #expect(
            try await second.data(
                for: url, authorizer: server.authorization("second-listener").authorizer, authorizationRevision: 2)
                == ArtworkTestServer.imageData)
        #expect(server.requests.count == 1)
        let files = try FileManager.default.contentsOfDirectory(at: server.directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        #expect(try Data(contentsOf: #require(files.first)) == ArtworkTestServer.imageData)
    }

    /// The half-width cover of low data mode must not stand in for the full one once the mode is off.
    @Test func aCoverKeptInLowDataModeIsKeptWholeLater() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        let kept = server.directory.appending(path: "kept", directoryHint: .isDirectory)
        let cache = ArtworkDiskCache(
            directory: server.directory.appending(path: "cache", directoryHint: .isDirectory), keptDirectory: kept,
            session: server.session)
        let cover = server.url("/Items/album/Images/Primary").appending(
            queryItems: [URLQueryItem(name: "fillWidth", value: "600")])

        #expect(await !cache.keep(cover, authorizer: nil, savesData: true))
        #expect(server.requests.map { $0.url?.query() } == ["fillWidth=300"])
        #expect(await cache.keep(cover, authorizer: nil, savesData: false))
        #expect(server.requests.map { $0.url?.query() } == ["fillWidth=300", "fillWidth=600"])
        #expect(try kept.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        await cache.keepOnly([cover])
        #expect(try FileManager.default.contentsOfDirectory(atPath: kept.path(percentEncoded: false)).count == 1)
        await cache.keepOnly([])
        #expect(try FileManager.default.contentsOfDirectory(atPath: kept.path(percentEncoded: false)).isEmpty)
    }

    @Test func redirectsReauthorizeAndStripInheritedListenerHeaders() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        let originalURL = server.url("/allstarr/v1/mixes/rotation/cover")
        let delegate = ArtworkRedirectDelegate(authorizer: server.authorization("listener").authorizer)
        let original = delegate.authorizedRequest(URLRequest(url: originalURL))
        let task = server.session.dataTask(with: original)
        defer { task.cancel() }
        let response = try #require(
            HTTPURLResponse(url: originalURL, statusCode: 302, httpVersion: nil, headerFields: nil))
        for url in [
            server.url("/allstarr/v1/releases/release/cover"),
            server.url("/allstarr/v1/mixes/rotation/cover", host: server.cdnHost),
            server.url("/Items/album/Images/Primary"),
        ] {
            var inherited = original
            inherited.url = url
            let redirected = try #require(
                await delegate.urlSession(
                    server.session, task: task, willPerformHTTPRedirection: response, newRequest: inherited
                ))
            let headers = server.authorization("listener").headers(for: url)
            #expect(redirected.value(forHTTPHeaderField: "Authorization") == headers?["Authorization"])
            #expect(
                redirected.value(forHTTPHeaderField: "X-Allstarr-Title-Markers") == headers?["X-Allstarr-Title-Markers"]
            )
        }
        var insecure = original
        insecure.url = URL(string: "http://unapproved.example/allstarr/v1/mixes/rotation/cover")!
        #expect(
            await delegate.urlSession(
                server.session, task: task, willPerformHTTPRedirection: response, newRequest: insecure
            ) == nil)
    }

    @Test func remoteHTTPIsStillRefusedBeforeSendingHeaders() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        let cache = ArtworkDiskCache(directory: nil, session: server.session)
        let url = URL(string: "http://\(server.host)/allstarr/v1/mixes/rotation/cover")!
        await #expect(throws: URLError(.appTransportSecurityRequiresSecureConnection)) {
            _ = try await cache.data(for: url, authorizer: server.authorization("listener").authorizer)
        }
        #expect(server.requests.isEmpty)
    }

    @Test func approvedActiveHTTPOriginCanDownloadAndReadCachedArtwork() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        var components = try #require(URLComponents(url: server.url("/"), resolvingAgainstBaseURL: false))
        components.scheme = "http"
        let address = try #require(components.url)
        let authorization = ArtworkAuthorization(serverURL: address, headers: ["Authorization": "listener"])
        let url = address.appending(path: "allstarr/v1/mixes/rotation/cover")
        let first = ArtworkDiskCache(directory: server.directory, session: server.session)
        #expect(try await first.data(for: url, authorizer: authorization.authorizer) == ArtworkTestServer.imageData)
        let reopened = ArtworkDiskCache(directory: server.directory, session: server.session)
        #expect(try await reopened.data(for: url, authorizer: authorization.authorizer) == ArtworkTestServer.imageData)
        #expect(server.requests.count == 1)
        #expect(server.requests.first?.value(forHTTPHeaderField: "Authorization") == "listener")

        await #expect(throws: URLError(.appTransportSecurityRequiresSecureConnection)) {
            _ = try await reopened.data(for: url)
        }
        #expect(server.requests.count == 1)
    }

    @MainActor
    @Test func HTTPArtworkRetriesAfterConsentAndRejectsMemoryCacheAfterSignOut() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        var components = try #require(URLComponents(url: server.url("/"), resolvingAgainstBaseURL: false))
        components.scheme = "http"
        let address = try #require(components.url)
        let url = address.appending(path: "Items/album/Images/Primary")
        let pipeline = ArtworkPipeline(disk: ArtworkDiskCache(directory: nil, session: server.session))
        let before = pipeline.requestRevision(for: url)
        await #expect(throws: URLError(.appTransportSecurityRequiresSecureConnection)) {
            _ = try await pipeline.image(for: url, pixelSize: 64)
        }
        pipeline.authorizer =
            ArtworkAuthorization(serverURL: address, headers: ["Authorization": "listener"]).authorizer
        #expect(pipeline.requestRevision(for: url) != before)
        #expect(try await pipeline.image(for: url, pixelSize: 64).image.width == 1)
        _ = try await pipeline.palette(for: url)
        #expect(server.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "listener" })

        pipeline.authorizer = nil
        await #expect(throws: URLError(.appTransportSecurityRequiresSecureConnection)) {
            _ = try await pipeline.image(for: url, pixelSize: 64)
        }
        await #expect(throws: URLError(.appTransportSecurityRequiresSecureConnection)) {
            _ = try await pipeline.palette(for: url)
        }
    }

    @Test func approvedHTTPRedirectsKeepConsentScopedToTheActiveHost() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        var components = try #require(URLComponents(url: server.url("/"), resolvingAgainstBaseURL: false))
        components.scheme = "http"
        let address = try #require(components.url)
        let url = address.appending(path: "allstarr/v1/mixes/rotation/cover")
        let delegate = ArtworkRedirectDelegate(
            authorizer: ArtworkAuthorization(
                serverURL: address, headers: ["Authorization": "listener"]
            ).authorizer)
        let original = delegate.authorizedRequest(URLRequest(url: url))
        let task = server.session.dataTask(with: original)
        defer { task.cancel() }
        let response = try #require(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil))
        let sameOrigin = try #require(
            await delegate.urlSession(
                server.session, task: task, willPerformHTTPRedirection: response, newRequest: original
            ))
        #expect(sameOrigin.value(forHTTPHeaderField: "Authorization") == "listener")

        var redirected = original
        components.port = 8443
        redirected.url = try #require(components.url).appending(path: "allstarr/v1/mixes/rotation/cover")
        let differentPort = try #require(
            await delegate.urlSession(
                server.session, task: task, willPerformHTTPRedirection: response, newRequest: redirected
            ))
        #expect(differentPort.value(forHTTPHeaderField: "Authorization") == nil)

        components.host = server.cdnHost
        redirected.url = try #require(components.url)
        #expect(
            await delegate.urlSession(
                server.session, task: task, willPerformHTTPRedirection: response, newRequest: redirected
            ) == nil)
    }
}

final class ArtworkTestServer: Sendable {
    struct Reply: Sendable {
        let status: Int
        let data: Data
        static let image = Reply(status: 200, data: ArtworkTestServer.imageData)
    }

    static let imageData: Data = {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }()
    let host = UUID().uuidString.lowercased() + ".test"
    let cdnHost = UUID().uuidString.lowercased() + ".test"
    let directory = FileManager.default.temporaryDirectory.appending(path: "artwork authorization \(UUID().uuidString)")
    let session: URLSession
    private let recordedRequests = Mutex<[URLRequest]>([])

    var requests: [URLRequest] { recordedRequests.withLock { $0 } }

    init(reply: @escaping @Sendable (URLRequest) throws -> Reply) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [ArtworkTestProtocol.self]
        session = URLSession(configuration: configuration)
        let handler: @Sendable (URLRequest) throws -> Reply = { [self] request in
            recordedRequests.withLock { $0.append(request) }
            return try reply(request)
        }
        ArtworkTestProtocol.handlers.withLock {
            $0[host] = handler
            $0[cdnHost] = handler
        }
    }

    func url(_ path: String, host: String? = nil, port: Int? = nil) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host ?? self.host
        components.port = port
        components.path = "/jellyfin" + path
        return components.url!
    }

    func authorization(_ token: String) -> ArtworkAuthorization {
        ArtworkAuthorization(
            serverURL: url("/"), headers: ["Authorization": token, "X-Allstarr-Title-Markers": "none"])
    }

    func close() {
        session.endRequests()
        ArtworkTestProtocol.handlers.withLock {
            $0[host] = nil
            $0[cdnHost] = nil
        }
        try? FileManager.default.removeItem(at: directory)
    }
}

// The handlers Mutex guards the registry; URLSession owns each protocol's request and client.
private final class ArtworkTestProtocol: URLProtocol, @unchecked Sendable {
    static let handlers = Mutex<[String: @Sendable (URLRequest) throws -> ArtworkTestServer.Reply]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try #require(request.url)
            let host = try #require(url.host(percentEncoded: false))
            let handler = try #require(Self.handlers.withLock { $0[host] })
            let reply = try handler(request)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: reply.status, httpVersion: nil, headerFields: ["Content-Type": "image/png"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
#else
@Test(.disabled("DesignSystem is iOS-only and is not a dependency of the native macOS test target."))
func artworkAuthorizationNeedsNativeTestTargetAccess() {}
#endif
