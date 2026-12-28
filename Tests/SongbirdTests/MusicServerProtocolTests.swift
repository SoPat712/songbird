import Foundation
import HTTPTypes
import LyricsKit
import OpenAPIRuntime
import PlaybackEngine
import ServerKit
import SongbirdModels
import Synchronization
import Testing

#if canImport(DesignSystem)
import CoreGraphics
import ImageIO
@testable import DesignSystem
#endif

struct MusicServerProtocolTests {
    @Test func inMemoryBackendWorksThroughEachLibraryInterface() async throws {
        let track = PlayableTrack(id: "song", title: "A song", artist: "An artist")
        let backend = InMemoryMusicLibrary(tracks: [LibraryTrack(track: track)])
        let library: any MusicLibraryClient = backend
        let browsing: any MusicLibraryBrowsing = library
        let searching: any MusicLibrarySearching = library
        let favorites: any MusicLibraryFavorites = library
        let playlists: any MusicLibraryPlaylists = library
        let home: any MusicLibraryHome = library
        let lyrics: any MusicLibraryLyrics = library

        let songs = try await browsing.songs(startIndex: 0, limit: 10)
        let results = try await searching.search("song")
        let saved = try await favorites.favoriteSongs(startIndex: 0, limit: 10)
        let listed = try await playlists.playlists()
        let shelves = await home.homeSections()
        let words = try await lyrics.lyrics(itemId: track.id, allstarrRich: false)
        #expect(songs.songs.map(\.track) == [track])
        #expect(results.merged == [.song(LibraryTrack(track: track))])
        #expect(saved.songs.isEmpty)
        #expect(listed.isEmpty)
        #expect(!shelves.hasLoadedSection)
        #expect(words == nil)
        #expect(browsing.scope == backend.scope)
        #expect(try await browsing.playableTrack(id: track.id) == track)
        let item = try await browsing.item(id: track.id, kind: .song)
        #expect(item.id == track.id)
    }

    @Test func streamReportingAndSignInHaveIndependentBackends() async throws {
        let resolver: any MusicStreamResolving = InMemoryMusicStreamResolver()
        let reports = InMemoryMusicPlaybackReporter()
        let reporter: any MusicPlaybackReporting = reports
        let probe: any ServerProbing = InMemoryMusicServerProbe()
        let authentication: any ServerAuthenticating = InMemoryMusicAuthentication()
        let address = try #require(URL(string: "https://music.test"))
        let track = PlayableTrack(id: "song", title: "A song", artist: "An artist")

        let source = try await resolver.source(for: track)
        guard case .file(_, let headers, _) = source else {
            Issue.record("Expected an original file stream")
            return
        }
        #expect(headers.isEmpty)
        await reporter.started(
            track: track, playSessionId: "play", positionSeconds: 0, isPaused: false, method: .directPlay)
        await reporter.progress(
            track: track, playSessionId: "play", positionSeconds: 1, isPaused: false, method: .directPlay)
        await reporter.stopped(track: track, playSessionId: "play", positionSeconds: 2)
        let events = await reports.events
        #expect(events == ["started:play", "progress:play", "stopped:play"])
        let server = try await probe.firstReachable([address])
        let signIn = try await authentication.signIn(at: address, username: "listener", password: "")
        #expect(server.id == signIn.serverId)
        #expect(try await authentication.publicUsers(at: address).isEmpty)
        #expect(try await authentication.isQuickConnectEnabled(at: address) == false)
    }

    @Test func streamProtocolForwardsSecondsAndDefaultsToTheBeginning() async throws {
        let backend = OffsetMusicStreamResolver()
        let resolver: any MusicStreamResolving = backend
        let engineResolver: any StreamResolving = resolver
        let track = PlayableTrack(id: "song", title: "A song", artist: "An artist")
        _ = try await resolver.source(for: track, startOffset: 12.25)
        _ = try await engineResolver.source(for: track)
        let offsets = await backend.offsets
        #expect(offsets == [12.25, 0])
    }

    @Test func jellyfinTranslatesSecondsToTicksWithoutChangingZeroOffsetURLs() async throws {
        let connection = jellyfinConnection()
        let resolver = connection.musicStreamResolver(networkKind: { .wifi }, playSessionId: { "session" })
        let track = PlayableTrack(id: "song", title: "A song", artist: "An artist", container: "opus")
        let initial = try await resolver.source(for: track)
        let explicitBeginning = try await resolver.source(for: track, startOffset: 0)
        let resumed = try await resolver.source(for: track, startOffset: 12.25)
        guard case .transcode(let initialURL, let initialHeaders, _) = initial,
            case .transcode(let beginningURL, let beginningHeaders, _) = explicitBeginning,
            case .transcode(let resumedURL, let resumedHeaders, _) = resumed
        else {
            Issue.record("Expected MP3 transcodes")
            return
        }
        #expect(initialURL == beginningURL)
        #expect(initialHeaders == beginningHeaders)
        #expect(query(initialURL)["startTimeTicks"] == nil)
        #expect(query(resumedURL)["startTimeTicks"] == "122500000")
        #expect(query(resumedURL)["timeOffset"] == nil)
        #expect(query(resumedURL)["offset"] == nil)
        #expect(query(resumedURL)["playSessionId"] == "session")
        #expect(resumedHeaders == connection.headers)
        #expect(query(resumedURL)["api_key"] == nil)
        let original = try await resolver.source(
            for: PlayableTrack(id: "original", title: "A song", artist: "An artist", container: "flac"),
            startOffset: 12.25
        )
        guard case .file(let url, _, _) = original else {
            Issue.record("Expected an original file")
            return
        }
        #expect(query(url)["startTimeTicks"] == nil)
        #expect(query(url)["static"] == "true")
    }

    @Test(arguments: [Double(-1), .nan, .infinity, .greatestFiniteMagnitude])
    func jellyfinRejectsInvalidTranscodeOffsets(offset: Double) async throws {
        let resolver = jellyfinConnection().musicStreamResolver(networkKind: { .wifi })
        let track = PlayableTrack(id: "song", title: "A song", artist: "An artist", container: "opus")
        await #expect(throws: URLError(.badURL)) {
            _ = try await resolver.source(for: track, startOffset: offset)
        }
    }

    @Test func jellyfinArtworkKeepsItsExistingURLAndCacheIdentity() throws {
        let library: any MusicLibraryBrowsing = JellyfinLibrary(connection: jellyfinConnection())
        let url = try #require(library.artworkURL(itemId: "album", tag: "cover tag", width: 600))
        #expect(
            url.absoluteString
                == "https://music.example/jellyfin/Items/album/Images/Primary?fillWidth=600&quality=90&tag=cover%20tag")
        #expect(library.artworkURL(itemId: "album", tag: nil, width: 600) == nil)
        #if canImport(DesignSystem)
        #expect(ArtworkCacheIdentity.url(for: url) == url)
        #endif
    }

    #if canImport(DesignSystem)
    @MainActor
    @Test func signedArtworkLoadsWithAuthenticationAndReusesMemoryAndDiskAcrossSalts() async throws {
        let context = try #require(
            CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let png = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        let image = try #require(context.makeImage())
        CGImageDestinationAddImage(destination, image, nil)
        let finalized = CGImageDestinationFinalize(destination)
        #expect(finalized)
        let imageData = png as Data
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"]
                ))
            return (response, imageData)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Protocol Artwork \(UUID().uuidString)", isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = ArtworkDiskCache(directory: directory, session: server.session, limit: .standard)
        let pipeline = ArtworkPipeline(disk: disk)
        let first = signedCoverURL(at: server.address, salt: "first")
        let second = signedCoverURL(at: server.address, salt: "second")
        let firstRequest = ArtworkImageRequest(url: first, size: CGSize(width: 64, height: 64), scale: 1)
        let secondRequest = ArtworkImageRequest(url: second, size: CGSize(width: 64, height: 64), scale: 1)
        #expect(firstRequest == secondRequest)
        _ = try await pipeline.image(for: first, pixelSize: 64)
        _ = try await pipeline.image(for: second, pixelSize: 64)
        let reopened = ArtworkPipeline(
            disk: ArtworkDiskCache(directory: directory, session: server.session, limit: .standard))
        let loaded = try await reopened.image(for: second, pixelSize: 64)
        #expect(loaded.image.width == 1)
        let sent = requests.withLock { $0 }
        #expect(sent.count == 1)
        #expect(sent.first?.url == first)
        #expect(query(first)["t"] == "token-first")
        #expect(query(first)["s"] == "first")
        #expect(query(ArtworkCacheIdentity.url(for: first)) == ["id": "cover", "size": "320"])
    }

    private func signedCoverURL(at address: URL, salt: String) -> URL {
        var components = URLComponents(
            url: address.appending(path: "rest/getCoverArt.view"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "u", value: "listener"), URLQueryItem(name: "t", value: "token-\(salt)"),
            URLQueryItem(name: "s", value: salt), URLQueryItem(name: "id", value: "cover"),
            URLQueryItem(name: "size", value: "320"),
        ]
        return components.url!
    }
    #endif

    @Test(arguments: ["Jellyfin", "Allstarr"])
    func probeExposesProductMetadataAndRetainsVerifiedIdentity(product: String) async throws {
        let requests = Mutex<[URLRequest]>([])
        let json = #"{"Id":"server","ServerName":"Living room","Version":"10.11.11","ProductName":"\#(product)"}"#
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, Data(json.utf8))
        }
        let probe: any ServerProbing = ServerProbe(session: server.session)
        let result = try await probe.probe(at: server.address)
        let summary = try await probe.summary(at: server.address, timeout: 6, reuseVerified: true)
        #expect(result.summary == summary)
        #expect(result.summary.name == "Living room")
        #expect(result.productName == product)
        #expect(result.productVersion == "10.11.11")
        #expect(result.kind == (product == "Allstarr" ? .allstarr : .jellyfin))
        #expect(result.apiVersion == nil)
        #expect(!result.isOpenSubsonic)
        #expect(result.extensions.isEmpty)
        let sent = requests.withLock { $0 }
        #expect(sent.count == 1)
        #expect(sent.first?.url?.path(percentEncoded: false) == "/System/Info/Public")
        #expect(sent.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func jellyfinGenericReadsAndFavoritesIgnoreTheSuppliedKind() async throws {
        let transport = ProtocolJellyfinTransport()
        let library: any MusicLibraryClient = JellyfinLibrary(connection: jellyfinConnection(), transport: transport)
        for kind in [MusicItemKind.song, .album, .artist, .playlist] {
            let item = try await library.item(id: "same-id", kind: kind)
            #expect(item.id == "same-id")
            #expect(item.isFavorite)
            try await library.setFavorite(true, itemId: "same-id", kind: kind)
        }
        let requests = await transport.requests
        let reads = requests.filter { $0.operation == "GetItem" }
        let favorites = requests.filter { $0.operation == "MarkFavoriteItem" }
        #expect(reads.count == 4)
        #expect(favorites.count == 4)
        #expect(reads.allSatisfy { $0.request.path?.hasPrefix("/Items/same-id?") == true })
        #expect(
            favorites.allSatisfy {
                $0.request.method == .post && $0.request.path?.hasPrefix("/UserFavoriteItems/same-id") == true
            })
    }

    @Test func jellyfinPlaylistProtocolRenamesAndDeletesWithAuthenticationAndInvalidation() async throws {
        let connection = jellyfinConnection(isAllstarr: true)
        let transport = ProtocolJellyfinTransport()
        let library: any MusicLibraryClient = JellyfinLibrary(connection: connection, transport: transport)
        let playlists: any MusicLibraryPlaylists = library
        _ = try await library.item(id: "playlist", kind: .playlist)
        try await playlists.renamePlaylist(id: "playlist", name: "New name")
        _ = try await library.item(id: "playlist", kind: .playlist)
        try await playlists.deletePlaylist(id: "playlist")
        _ = try await library.item(id: "playlist", kind: .playlist)
        let requests = await transport.requests
        #expect(requests.map(\.operation) == ["GetItem", "UpdatePlaylist", "GetItem", "DeleteItem", "GetItem"])
        let rename = try #require(requests.first { $0.operation == "UpdatePlaylist" })
        let deletion = try #require(requests.first { $0.operation == "DeleteItem" })
        #expect(rename.request.method == .post)
        #expect(rename.request.path == "/jellyfin/Playlists/playlist")
        let fields = try #require(try JSONSerialization.jsonObject(with: rename.body) as? [String: String])
        #expect(fields == ["Name": "New name"])
        #expect(deletion.request.method == .delete)
        #expect(deletion.request.path == "/jellyfin/Items/playlist")
        #expect(deletion.body.isEmpty)
        for edit in [rename, deletion] {
            #expect(edit.request.headerFields[.authorization] == connection.authorization)
            let markers = try #require(HTTPField.Name("X-Allstarr-Title-Markers"))
            #expect(edit.request.headerFields[markers] == "none")
        }
    }

    @Test(arguments: [401, 403, 404, 503])
    func jellyfinPlaylistEditsSurfaceFailuresWithoutRetrying(status: Int) async throws {
        let transport = ProtocolJellyfinTransport(editStatus: status)
        let playlists: any MusicLibraryPlaylists = JellyfinLibrary(
            connection: jellyfinConnection(), transport: transport)
        await #expect(throws: (any Error).self) { try await playlists.renamePlaylist(id: "playlist", name: "Name") }
        await #expect(throws: (any Error).self) { try await playlists.deletePlaylist(id: "playlist") }
        let requests = await transport.requests
        #expect(requests.map(\.operation) == ["UpdatePlaylist", "DeleteItem"])
    }

    private func jellyfinConnection(isAllstarr: Bool = false) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "listener-token",
            deviceId: "device", userId: "listener", isAllstarr: isAllstarr
        )
    }

    private func query(_ url: URL) -> [String: String] {
        Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            }, uniquingKeysWith: { first, _ in first })
    }
}

/// A minimal immutable backend for protocol fixtures, with no generated API types or network requests.
struct InMemoryMusicLibrary: MusicLibraryBrowsing, MusicLibrarySearching, MusicLibraryFavorites,
    MusicLibraryPlaylists, MusicLibraryHome, MusicLibraryLyrics
{
    let tracks: [LibraryTrack]
    /// The artists whose songs the server doesn't answer for.
    var silentArtists: Set<String> = []
    let capabilities = MusicServerCapabilities()
    let scope = MusicLibraryScope("in-memory-library")

    func invalidateReads() {}

    func albums(sort: AlbumSort, startIndex: Int, limit: Int) async throws -> (albums: [AlbumSummary], total: Int) {
        ([], 0)
    }

    func album(id: String, includesMoreFromArtist: Bool) async throws -> AlbumDetail {
        throw URLError(.resourceUnavailable)
    }

    func moreFromArtist(ofAlbum id: String) async throws -> [AlbumSummary] { [] }

    func artists(sort: ArtistSort, startIndex: Int, limit: Int) async throws -> (artists: [ArtistSummary], total: Int) {
        ([], 0)
    }

    func artistSummary(id: String) async throws -> ArtistSummary { throw URLError(.resourceUnavailable) }

    func artist(id: String) async throws -> ArtistDetail { throw URLError(.resourceUnavailable) }

    func songs(sort: SongSort, startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int) {
        (Array(tracks.dropFirst(startIndex).prefix(limit)), tracks.count)
    }

    func songDetail(id: String) async throws -> SongDetail { throw URLError(.resourceUnavailable) }

    func shuffleStart(
        sort: SongSort, limit: Int
    ) async throws -> (songs: [LibraryTrack], total: Int, nextStartIndex: Int) {
        let songs = Array(tracks.prefix(limit))
        return (songs, tracks.count, songs.count)
    }

    func artistSongs(id: String, startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int) {
        guard !silentArtists.contains(id) else { throw URLError(.timedOut) }
        let songs = tracks.filter { $0.track.artistId == id }
        return (Array(songs.dropFirst(startIndex).prefix(limit)), songs.count)
    }

    func songOffset(before letter: String) async throws -> Int { throw SongOffsetError.unavailable }

    func musicLibrarySongCount(before: String?, atOrAfter: String?) async throws -> Int { tracks.count }

    func musicGenres(matching term: String, limit: Int) async throws -> [String] { [] }

    func genreSongs(named genre: String, limit: Int) async throws -> [LibraryTrack] { [] }

    func albums(in decade: Decade, startIndex: Int, limit: Int) async throws -> (albums: [AlbumSummary], total: Int) {
        ([], 0)
    }

    func albums(
        in decade: Decade, sort: MusicDecadeAlbumSort, startIndex: Int, limit: Int
    ) async throws -> (albums: [AlbumSummary], total: Int) { ([], 0) }

    func musicLibraries() async throws -> [MusicLibrary] { [] }

    func libraryOverview() async -> LibraryOverviewSections { LibraryOverviewSections() }

    func libraryLanding(limit: Int) async -> LibraryLandingSections {
        LibraryLandingSections(songs: tracks.count, albums: 0, playlists: 0, saved: [], hasSavedError: false)
    }

    func libraryCounts() async throws -> (songs: Int, albums: Int, playlists: Int) { (tracks.count, 0, 0) }

    func item(id: String, kind: MusicItemKind) async throws -> MusicLibraryItem {
        guard kind == .song else { throw URLError(.resourceUnavailable) }
        guard let song = tracks.first(where: { $0.id == id }) else { throw URLError(.resourceUnavailable) }
        return MusicLibraryItem(id: song.id, isFavorite: song.isFavorite, albumArtist: nil)
    }

    func playableTrack(id: String) async throws -> PlayableTrack {
        guard let track = tracks.first(where: { $0.id == id })?.track else { throw URLError(.resourceUnavailable) }
        return track
    }

    func artworkURL(itemId: String, tag: String?, width: Int) -> URL? { nil }

    func albumGain(for track: PlayableTrack, cachedOnly: Bool) async throws -> Float? { track.albumGain }

    func similarTracks(to itemId: String, limit: Int) async throws -> [PlayableTrack] { [] }

    func similarAlbums(to albumId: String, limit: Int) async throws -> [AlbumSummary] { [] }

    func search(_ term: String, limit: Int, libraryOnly: Bool, session: URLSession) async throws -> SearchResults {
        let hits = tracks.filter { $0.track.title.localizedCaseInsensitiveContains(term) }.prefix(limit).map(
            SearchHit.song)
        return SearchResults(top: hits.first, merged: hits)
    }

    func favoriteSongs(startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int) {
        let favorites = tracks.filter(\.isFavorite)
        return (Array(favorites.dropFirst(startIndex).prefix(limit)), favorites.count)
    }

    func savedItemsPage(
        startIndex: Int, limit: Int
    ) async throws -> (items: [SearchHit], total: Int, nextStartIndex: Int) {
        let page = try await favoriteSongs(startIndex: startIndex, limit: limit)
        return (page.songs.map(SearchHit.song), page.total, startIndex + page.songs.count)
    }

    func recentlySaved(limit: Int) async throws -> [SearchHit] {
        tracks.filter(\.isFavorite).prefix(limit).map(SearchHit.song)
    }

    func setFavorite(_ isFavorite: Bool, itemId: String, kind: MusicItemKind) async throws {
        throw URLError(.unsupportedURL)
    }

    func playlists(progress: (@Sendable ([PlaylistSummary]) async -> Void)?) async throws -> [PlaylistSummary] { [] }

    func libraryPlaylists(progress: (@Sendable (LibraryPlaylists) async -> Void)?) async throws -> LibraryPlaylists {
        LibraryPlaylists(all: [], filtered: [])
    }

    func playlistsForAdding() async throws -> [PlaylistSummary] { [] }

    func allPlaylists() async throws -> [PlaylistSummary] { [] }

    func playlist(id: String, entryLimit: Int?) async throws -> PlaylistDetail { throw URLError(.resourceUnavailable) }

    func playlistPresentation(id: String, limit: Int) async throws -> PlaylistPresentation {
        throw URLError(.resourceUnavailable)
    }

    func playlistEntries(
        id: String, startIndex: Int, limit: Int
    ) async throws -> (entries: [PlaylistDetail.Entry], total: Int) { ([], 0) }

    func playlistEntryPage(id: String, startIndex: Int, limit: Int) async throws -> PlaylistEntryPage {
        PlaylistEntryPage(entries: [], dateAddedByEntryID: [:], nextStartIndex: startIndex, total: 0)
    }

    func playlistEntryPages(
        id: String, from startIndex: Int, through end: Int, total: Int, limit: Int, concurrency: Int
    ) async throws -> [PlaylistEntryPage] { [] }

    func playlistMembership(of songIDs: [String], inPlaylist id: String) async throws -> Set<String> { [] }

    func playlists(featuringAlbum albumId: String) async throws -> [PlaylistAppearance] { [] }

    func playlistUpdatedDate(id: String) async throws -> Date? { nil }

    func add(_ itemIds: [String], toPlaylist playlistId: String) async throws { throw URLError(.unsupportedURL) }

    func remove(entryIds: [String], fromPlaylist playlistId: String) async throws { throw URLError(.unsupportedURL) }

    func move(entryId: String, inPlaylist playlistId: String, to index: Int) async throws {
        throw URLError(.unsupportedURL)
    }

    func createPlaylist(named name: String, itemIds: [String]) async throws -> PlaylistSummary {
        throw URLError(.unsupportedURL)
    }

    func renamePlaylist(id: String, name: String) async throws { throw URLError(.unsupportedURL) }

    func deletePlaylist(id: String) async throws { throw URLError(.unsupportedURL) }

    func pinnedPlaylistIds() async throws -> [String] { [] }

    func setPinnedPlaylistIds(_ ids: [String]) async throws { throw URLError(.unsupportedURL) }

    func lyrics(itemId: String, allstarrRich: Bool) async throws -> Lyrics? { nil }
}

struct InMemoryMusicStreamResolver: MusicStreamResolving {
    func source(for track: PlayableTrack, startOffset: TimeInterval) async throws -> StreamSource {
        .file(url: URL(string: "https://music.test/stream")!, headers: [:], container: track.container)
    }
}

actor InMemoryMusicPlaybackReporter: MusicPlaybackReporting {
    private(set) var events: [String] = []

    func started(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, isPaused: Bool,
        method: MusicPlaybackMethod
    ) async {
        events.append("started:\(playSessionId)")
    }

    func progress(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, isPaused: Bool,
        method: MusicPlaybackMethod
    ) async {
        events.append("progress:\(playSessionId)")
    }

    func stopped(track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval) async {
        events.append("stopped:\(playSessionId)")
    }
}

struct InMemoryMusicServerProbe: ServerProbing {
    func probe(
        at address: URL, timeout: TimeInterval, securityPolicy: TransportSecurityPolicy, reuseVerified: Bool
    ) async throws -> ServerProbeResult {
        ServerProbeResult(
            summary: try await summary(
                at: address, timeout: timeout, securityPolicy: securityPolicy, reuseVerified: reuseVerified),
            kind: .jellyfin, productName: "Music", productVersion: nil
        )
    }

    func summary(
        at address: URL, timeout: TimeInterval, securityPolicy: TransportSecurityPolicy, reuseVerified: Bool
    ) async throws -> ServerSummary {
        ServerSummary(id: "memory", name: "Music", version: nil, address: address)
    }

    func firstReachable(
        _ candidates: [URL], timeout: TimeInterval, securityPolicy: TransportSecurityPolicy, serverId: String?,
        reuseVerified: Bool
    ) async throws -> ServerSummary {
        guard let address = candidates.first else { throw ServerError.badAddress }
        return try await summary(
            at: address, timeout: timeout, securityPolicy: securityPolicy, reuseVerified: reuseVerified)
    }
}

struct InMemoryMusicAuthentication: ServerAuthenticating {
    func signIn(at address: URL, username: String, password: String) async throws -> SignInResult {
        SignInResult(serverId: "memory", userId: username, userName: username, accessToken: "")
    }
}

private actor OffsetMusicStreamResolver: MusicStreamResolving {
    private(set) var offsets: [TimeInterval] = []

    func source(for track: PlayableTrack, startOffset: TimeInterval) async throws -> StreamSource {
        offsets.append(startOffset)
        return .transcode(url: URL(string: "https://music.test/stream")!, headers: [:], container: "mp3")
    }
}

private actor ProtocolJellyfinTransport: ClientTransport {
    struct Request: Sendable {
        let request: HTTPRequest
        let operation: String
        let body: Data
    }

    private(set) var requests: [Request] = []
    private let editStatus: Int

    init(editStatus: Int = 204) { self.editStatus = editStatus }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let data: Data
        if let body { data = try await Data(collecting: body, upTo: 1_000_000) } else { data = Data() }
        requests.append(Request(request: request, operation: operationID, body: data))
        if operationID == "UpdatePlaylist" || operationID == "DeleteItem" {
            return (HTTPResponse(status: .init(code: editStatus)), nil)
        }
        let json: String
        if operationID == "GetItem" {
            let id = request.path?.contains("same-id") == true ? "same-id" : "playlist"
            json = #"{"Id":"\#(id)","Name":"A playlist","UserData":{"IsFavorite":true}}"#
        } else {
            json = #"{"IsFavorite":true}"#
        }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
