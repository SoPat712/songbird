#if DEBUG
import SongbirdModels
import Foundation
import PlaybackEngine
import Player
import Security
import ServerKit
import SwiftUI

/// The Favorites page as a value the Library stack can be given, for the `favorites` tour route.
struct DebugFavoritesPage: Hashable {}

enum UITestSupport {
    struct Route: Sendable {
        let value: String

        var name: String { String(value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)[0]) }
        var query: String {
            value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first.map(
                String.init) ?? ""
        }

        var isOnboarding: Bool {
            switch name {
            case "onboarding-welcome", "onboarding-allstarr", "onboarding-server", "onboarding-signin",
                "onboarding-quickconnect":
                true
            default: false
            }
        }

        /// Debug screens built from preview data; they need no server or sign-in.
        var isFixture: Bool { name.hasPrefix("fixture-") }

        var screen: String {
            switch name {
            case "play-first-album": "home"
            // Settings became the You sheet's root.
            case "settings": "you"
            default: name
            }
        }

        var fixDestination: AllstarrFixDestination? {
            switch name {
            case "wrong-lyrics": .wrongLyrics
            case "wrong-song": .wrongSong
            case "play-from": .playFrom
            case "report-problem": .report
            default: nil
            }
        }
    }

    static var route: Route? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-SongbirdDebugRoute"),
            arguments.indices.contains(index + 1), !arguments[index + 1].isEmpty
        else { return nil }
        return Route(value: arguments[index + 1])
    }

    static var isResetRequested: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-SongbirdUITestReset"),
            arguments.indices.contains(index + 1)
        else { return false }
        return arguments[index + 1] == "YES"
    }

    /// Wipes local state before anything loads, when the tour requests it. Runs at launch, before
    /// the database opens, so it has to be synchronous; it only exists in debug builds.
    static func resetSynchronouslyIfRequested() {
        guard isResetRequested else { return }
        try? resetStorage()
    }

    @MainActor
    static func prepareLaunch(accounts: AccountManager) async {
        guard requiresLaunchPreparation else { return }
        await Task.detached(priority: .utility) {
            if let marker = markerURL { try? FileManager.default.removeItem(at: marker) }
        }.value
        // The onboarding tour uses a signed-out session without loading saved accounts.
        if route?.isOnboarding == true || route?.isFixture == true { return }
        // Await this view's account manager before deciding whether a sign-in is needed.
        await accounts.load()
        guard accounts.isLoaded else {
            if let route { await writeMarker(route: route, status: "failed", reason: "saved accounts unavailable") }
            return
        }
        guard accounts.accounts.isEmpty else { return }
        #if targetEnvironment(simulator)
        // `-SongbirdDebugSubsonicDemo` (the tour's `--subsonic-demo`): the routes run against Navidrome's public demo
        // server, signed in with its published demo account, to see the app on a Subsonic server.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSubsonicDemo") {
            await DebugSubsonicDemo.signIn(accounts: accounts)
            if accounts.accounts.isEmpty, let route {
                await writeMarker(route: route, status: "failed", reason: "demo sign-in")
            }
            return
        }
        #endif
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["SONGBIRD_UITEST_SERVER"], !server.isEmpty,
            let user = environment["SONGBIRD_UITEST_USER"], !user.isEmpty,
            let password = environment["SONGBIRD_UITEST_PASSWORD"], !password.isEmpty
        else {
            if let route { await writeMarker(route: route, status: "failed", reason: "sign-in environment missing") }
            return
        }
        // `SONGBIRD_UITEST_TRUST_CERTIFICATE`: the SHA-256 fingerprint of a certificate iOS doesn't trust, such as a
        // self-signed one, in hex. It is trusted for the server's host before the first request and saved with the
        // account, as when a listener trusts it at sign-in. The sign-in owns the trust until the account does.
        let trusted = trustedCertificates(from: environment["SONGBIRD_UITEST_TRUST_CERTIFICATE"], server: server)
        let trustAttempt = UUID()
        ServerTrust.shared.setPins(trusted, for: trustAttempt)
        defer { ServerTrust.shared.removePins(for: trustAttempt) }
        // Reasons name the step and the error's type or code, never account values.
        var step = "probe"
        do {
            // `SONGBIRD_UITEST_HEADERS`: the custom headers of a server behind a protected address, sent from the
            // first request and saved with the account, as a listener's own are.
            let headers = customHeaders(from: environment["SONGBIRD_UITEST_HEADERS"])
            // Simulators under build load take ~7 s to finish TLS; the 6 s default made tour sign-ins fail as unreachable.
            let summary = try await ServerProbe(customHeaders: headers)
                .firstReachable(ServerProbe.candidates(for: server), timeout: 20)
            step = "sign-in"
            let auth = headers.isEmpty ? accounts.auth : accounts.auth.withCustomHeaders(headers)
            let result = try await auth.signIn(at: summary.address, username: user, password: password)
            step = "add account"
            try await accounts.addAccount(
                server: summary, result: result, customHeaders: headers, trustedCertificates: trusted
            )
        } catch {
            let nsError = error as NSError
            let reason = "\(step): \(type(of: error)) \(nsError.domain) \(nsError.code)"
            if let route { await writeMarker(route: route, status: "failed", reason: reason) }
        }
    }

    /// One header per line, "Name: value".
    private static func customHeaders(from text: String?) -> CustomHeaders {
        CustomHeaders(
            (text ?? "").split(whereSeparator: \.isNewline).compactMap { line in
                guard let colon = line.firstIndex(of: ":") else { return nil }
                return CustomHeader(
                    name: line[..<colon].trimmingCharacters(in: .whitespaces),
                    value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                )
            })
    }

    /// The certificate with this fingerprint, trusted for the host of the server's address. Nothing when the
    /// text isn't a SHA-256 fingerprint.
    private static func trustedCertificates(from text: String?, server: String) -> ServerTrustPins {
        var pins = ServerTrustPins()
        guard let text, let certificate = ServerCertificate(fingerprint: text) else { return pins }
        for host in ServerProbe.candidates(for: server).compactMap({ ServerTrust.hostKey(for: $0) }) {
            pins.trust(certificate, forHost: host)
        }
        return pins
    }

    private static var hasSignInEnvironment: Bool {
        let environment = ProcessInfo.processInfo.environment
        return ["SONGBIRD_UITEST_SERVER", "SONGBIRD_UITEST_USER", "SONGBIRD_UITEST_PASSWORD"].allSatisfy {
            environment[$0]?.isEmpty == false
        }
    }

    static var requiresLaunchPreparation: Bool { route != nil || hasSignInEnvironment }

    private static var markerURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: "songbird-route-ready")
    }

    static func writeMarker(route: Route, status: String, reason: String? = nil) async {
        await Task.detached(priority: .utility) {
            var contents = ["route": route.value, "status": status]
            contents["reason"] = reason
            guard let marker = markerURL,
                let data = try? JSONEncoder().encode(contents)
            else { return }
            try? FileManager.default.createDirectory(
                at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: marker, options: .atomic)
        }.value
    }

    @MainActor
    static func openRoute(
        accounts: AccountManager, player: PlayerController, libraryRouter: BrowseRouter,
        usesTabletLayout: Bool,
        selectTab: (BrowseTab) -> Void,
        showLibrary: (LibrarySection) -> Void,
        showList: (LibraryListPage) -> Void,
        showYou: () -> Void,
        showDetails: (LibraryTrack) -> Void,
        showNowPlaying: () -> Void
    ) async {
        let session = UITestRouteSession.shared
        guard let route = session.begin() else { return }
        do {
            switch route.name {
            case "home", "home-scrolled", "home-made-for-you", "home-jump-back-in",
                "home-recently-played", "support", "play-on":
                selectTab(.home)
            case "library":
                if usesTabletLayout {
                    session.expect("playlists")
                    showLibrary(.playlists)
                } else {
                    selectTab(.library)
                }
            case "playlists": showLibrary(.playlists)
            case "artists": showLibrary(.artists)
            case "albums": showLibrary(.albums)
            case "songs": showLibrary(.songs)
            case "on-device": showLibrary(.onDevice)
            case "favorites":
                // Favorites opens from the Library list by a link of its own; the tour pushes it by a debug value.
                // A tablet has no Library page of its own: there it is one of the sidebar's.
                if usesTabletLayout {
                    showList(.favorites)
                } else {
                    selectTab(.library)
                    libraryRouter.path = []
                    libraryRouter.show(DebugFavoritesPage())
                }
            case "genres":
                if usesTabletLayout {
                    showList(.genres)
                } else {
                    selectTab(.library)
                    libraryRouter.path = []
                    libraryRouter.show(LibraryListPage.genres)
                }
            case "search", "search-results", "search-lyrics":
                selectTab(.search)
                if route.name != "search", route.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw RouteError.empty
                }
                if route.name == "search-lyrics", accounts.currentCapabilities?.supports(.lyricsSearch) != true {
                    session.finish(status: "unsupported")
                    return
                }
            case "you", "accounts", "settings", "settings-playback", "settings-eq", "settings-swipes",
                "settings-downloads", "settings-server",
                "settings-storage", "settings-library-requests",
                "settings-scrobbling":
                showYou()
            case "for-you", "for-you-listening", "for-you-recap", "for-you-releases":
                while !accounts.isLoaded, !accounts.loadFailed, !session.isFinished {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard !session.isFinished else { return }
                guard accounts.isLoaded else { throw RouteError.connection }
                guard accounts.currentCapabilities != nil else {
                    session.finish(status: "unsupported")
                    return
                }
                selectTab(.forYou)
                // `-SongbirdDebugReleasesProbe`: also reads the release inbox and prints what its pages would open by.
                // Reads only.
                if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugReleasesProbe"),
                    let connection = accounts.currentConnection
                {
                    let service = AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
                    Task {
                        do {
                            let inbox = try await service.releases()
                            func kind(_ id: String?) -> String {
                                guard let id else { return "none" }
                                return id.hasPrefix("ext-")
                                    ? "ext" : ["alb_", "art_", "trk_"].contains(where: id.hasPrefix) ? "v2" : "library"
                            }
                            let albums = Dictionary(grouping: inbox.releases.map { kind($0.albumId) }, by: { $0 })
                                .mapValues(\.count)
                            let artists = Dictionary(
                                grouping: inbox.releases.map { kind($0.artist.artistId) }, by: { $0 }
                            ).mapValues(\.count)
                            let followed = Dictionary(
                                grouping: inbox.followedArtists.map { kind($0.artistId) }, by: { $0 }
                            ).mapValues(\.count)
                            print(
                                "RELEASESPROBE releases \(inbox.releases.count), album ids \(albums.sorted { $0.key < $1.key }), artist ids \(artists.sorted { $0.key < $1.key }), covers \(inbox.releases.filter { $0.coverURL != nil }.count), artist pictures \(inbox.releases.filter { $0.artist.imageURL != nil }.count); follows \(inbox.followedArtists.count) \(followed.sorted { $0.key < $1.key })"
                            )
                            print(
                                "RELEASESPROBE rows "
                                    + inbox.releases.map {
                                        "\($0.title)|\($0.kind)|\($0.date ?? "-")|\($0.artist.name)|\($0.albumId)|\($0.artist.artistId ?? "-")"
                                    }.joined(separator: ";"))
                            print(
                                "RELEASESPROBE follows "
                                    + inbox.followedArtists.map { "\($0.name)|\($0.artistId ?? "-")" }.sorted().joined(
                                        separator: ";"))
                        } catch {
                            print("RELEASESPROBE failed \(error)")
                        }
                    }
                }
                // `-SongbirdDebugStatsProbe`: also reads the listener's stats for two periods and prints what the reader
                // made of them. Reads only.
                if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStatsProbe"),
                    let connection = accounts.currentConnection
                {
                    let listening = AllstarrListening(
                        connection: connection, capabilities: accounts.currentCapabilities)
                    Task {
                        // Each period twice: the server keeps what a first read fetched, so the second is the
                        // steady state and the one to time.
                        for period in [ListeningPeriod.month, .all, .month, .all, .year, .week, .year] {
                            do {
                                let year = period == .year ? Calendar.current.component(.year, from: .now) : nil
                                guard let stats = try await listening.stats(period, year: year) else {
                                    print("STATSPROBE \(period.rawValue) none")
                                    continue
                                }
                                let songs = stats.topSongs
                                let artists = stats.topArtists
                                let albums = stats.topAlbums
                                print(
                                    "STATSPROBE \(period.rawValue) plays \(stats.playCount); songs \(songs.count) (ids \(songs.filter { $0.id != nil }.count), artist ids \(songs.filter { $0.artistId != nil }.count), album ids \(songs.filter { $0.albumId != nil }.count), covers \(songs.filter { $0.artworkURL != nil }.count)); artists \(artists.count) (ids \(artists.filter { $0.id != nil }.count), covers \(artists.filter { $0.artworkURL != nil }.count)); albums \(albums.count) (ids \(albums.filter { $0.id != nil }.count), covers \(albums.filter { $0.artworkURL != nil }.count))"
                                )
                                print(
                                    "STATSPROBE \(period.rawValue) songs "
                                        + songs.map {
                                            "\($0.title)|\($0.artist ?? "-")|\($0.album ?? "-")|\($0.playCount)"
                                        }.joined(separator: ";"))
                                print(
                                    "STATSPROBE \(period.rawValue) artists "
                                        + artists.map { "\($0.name)|\($0.playCount)" }.joined(separator: ";"))
                                print(
                                    "STATSPROBE \(period.rawValue) albums "
                                        + albums.map { "\($0.title)|\($0.artist ?? "-")|\($0.playCount)" }.joined(
                                            separator: ";"))
                            } catch {
                                print("STATSPROBE \(period.rawValue) failed \(error)")
                            }
                        }
                    }
                }
                // `-SongbirdDebugMixProbe`: also reads the listener's first ready mix and prints its songs' ids in
                // order, and what each row names. Reads only.
                if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugMixProbe"),
                    let connection = accounts.currentConnection
                {
                    let service = AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
                    Task {
                        do {
                            let mixes = try await service.mixes()
                            // Each mix's kind, section and last rebuild in the server's order: what Made for you's
                            // freshest-first order has to work with.
                            let order = mixes.map { mix in
                                "\(mix.name)|\(mix.kind)|\(mix.section ?? "-")|\(mix.state.rawValue)|\(mix.updatedAt.map { $0.formatted(.iso8601) } ?? "-")"
                            }
                            FileHandle.standardError.write(
                                Data(("MIXPROBE order " + order.joined(separator: "; ") + "\n").utf8))
                            // Standard error, unbuffered: what the app prints to standard output is lost when the
                            // tour closes it.
                            func say(_ line: String) {
                                FileHandle.standardError.write(Data(("MIXPROBE " + line + "\n").utf8))
                            }
                            // `-SongbirdDebugMixProbeSource <id>` reads the mix kept from that service list (its
                            // `sourcePlaylistId`, e.g. a Last.fm top-tracks feed) instead of the first ready one. A source
                            // id has no spaces, which launch arguments split on.
                            let source = UserDefaults.standard.string(forKey: "SongbirdDebugMixProbeSource")
                            guard
                                let mix = mixes.first(where: { mix in
                                    source.map { mix.sourcePlaylistId == $0 }
                                        ?? (mix.state == .ready && mix.itemCount > 0)
                                })
                            else {
                                say("no ready mix among \(mixes.count)")
                                return
                            }
                            let songs = try await service.mixItems(mixId: mix.id)
                            let withArtist = songs.filter { $0.artistId != nil }.count
                            let withAlbum = songs.filter { $0.albumId != nil }.count
                            let withAlbumName = songs.filter { $0.album?.isEmpty == false }.count
                            let withCover = songs.filter { $0.artworkURL != nil }.count
                            say(
                                "mixes \(mixes.count); mix \(AllstarrMixID.dashed(mix.id)) lists \(mix.itemCount), read \(songs.count); artist ids \(withArtist), album ids \(withAlbum), album names \(withAlbumName), covers \(withCover)"
                            )
                            say("ids " + songs.map(\.id).joined(separator: ","))
                            say("artists " + songs.map { $0.artistId ?? "-" }.joined(separator: ","))
                            say("albums " + songs.map { $0.albumId ?? "-" }.joined(separator: ","))
                            say("album names " + songs.map { $0.album ?? "-" }.joined(separator: "|"))
                            let withLength = songs.filter { ($0.duration ?? 0) > 0 }.count
                            say(
                                "lengths \(withLength) of \(songs.count); first: "
                                    + songs.prefix(5).map {
                                        "\($0.title)|\($0.artist)|\($0.album ?? "-")|\(Int($0.duration ?? 0))"
                                    }.joined(separator: "; "))
                        } catch {
                            FileHandle.standardError.write(Data("MIXPROBE failed \(error)\n".utf8))
                        }
                    }
                }
            case "song-menu-first":
                session.finish(status: "unsupported")
                return
            case "follow-probe":
                // Follows and then unfollows one library artist as the signed-in listener and prints what the server
                // answered, to check the follow writes. An artist the listener already follows is left alone, and the
                // tour refuses this route on a read-only account (OWNER_READ_ONLY_ROUTES).
                selectTab(.home)
                let library = try await routeLibrary(accounts, session: session)
                while accounts.currentCapabilities == nil, !session.isFinished {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard let connection = accounts.currentConnection, !session.isFinished else {
                    throw RouteError.connection
                }
                let service = AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
                let followedBefore = Set(try await service.releases().followedArtists.compactMap(\.artistId))
                guard
                    let artist = try await library.artists(startIndex: 0, limit: 10).artists
                        .first(where: { !followedBefore.contains($0.id) })
                else { throw RouteError.empty }
                let followed = try await service.follow(artistId: artist.id)
                let during = try await service.releases().followedArtists
                let unfollowed = try await service.unfollow(artistId: artist.id)
                let after = try await service.releases().followedArtists
                func lists(_ artists: [AllstarrReleaseArtist]) -> Bool {
                    artists.contains { $0.artistId == artist.id || $0.name == artist.name }
                }
                print("FOLLOWPROBE artist \(artist.id) \"\(artist.name)\"; followed before: \(followedBefore.count)")
                print(
                    "FOLLOWPROBE follow answered \(followed?.artistId ?? "nil") \"\(followed?.name ?? "")\"; then listed: \(lists(during))"
                )
                print(
                    "FOLLOWPROBE unfollow answered \(unfollowed?.artistId ?? "nil") \"\(unfollowed?.name ?? "")\"; then listed: \(lists(after)); follows now: \(after.count)"
                )
                session.finish(status: "ready")
                return
            case "download-album", "download-playlist":
                // `download-album:<n>`: downloads the album n places down the list and waits until every song of it
                // is on the phone, then shows On this iPhone. For offline runs, where the server is cut off afterwards.
                // `download-playlist:<n>` does the same for the playlist n places down the Playlists list.
                // `download-album:<n>@small` asks for it at that download quality instead of the account's, and
                // `@offline` (or `-SongbirdDebugThenOffline`) switches Offline mode on once the album is on the phone,
                // so the launches that follow show the app as the listener sees it with the switch on.
                let library = try await routeLibrary(accounts, session: session)
                let parts = route.query.split(separator: "@").map(String.init)
                let place = max(0, parts.first.flatMap(Int.init) ?? 0)
                let quality = parts.dropFirst().compactMap(DownloadQuality.init(rawValue:)).first
                let thenOffline =
                    parts.dropFirst().contains("offline")
                    || ProcessInfo.processInfo.arguments.contains("-SongbirdDebugThenOffline")
                let downloads = DownloadManager.shared
                let title: String
                let ids: [String]
                if route.name == "download-playlist" {
                    let playlists = try await library.playlists()
                    guard playlists.indices.contains(place) else { throw RouteError.empty }
                    let detail = try await library.playlist(id: playlists[place].id)
                    title = detail.summary.name
                    ids = detail.entries.map(\.song.id)
                    await downloads.download(playlist: detail, quality: quality)
                } else {
                    guard let summary = try await library.albums(startIndex: place, limit: 1).albums.first else {
                        throw RouteError.empty
                    }
                    let detail = try await library.album(id: summary.id)
                    title = summary.title
                    ids = detail.tracks.map(\.id)
                    await downloads.download(album: detail, quality: quality)
                }
                var waited = 0
                while !ids.allSatisfy({ downloads.isDownloaded($0) }), waited < 600 {
                    try await Task.sleep(for: .milliseconds(500))
                    waited += 1
                }
                let bytes = downloads.downloadedItems.filter { ids.contains($0.track.id) }.reduce(Int64(0)) {
                    $0 + $1.bytes
                }
                print(
                    "DOWNLOADPROBE \(route.name == "download-playlist" ? "playlist" : "album") \(title) at \(quality?.rawValue ?? "the account's quality"): \(ids.filter { downloads.isDownloaded($0) }.count) of \(ids.count) songs, \(bytes / 1_000) kB, after \(waited / 2) s"
                )
                // The songs' covers and lyrics are kept before the line goes, as they would be given a minute.
                DownloadExtras.shared.check(accounts: accounts)
                await DownloadExtras.shared.settle()
                var withLyrics = 0
                var wordByWord = 0
                if let accountID = accounts.currentAccountId {
                    for id in ids {
                        guard let lyrics = await DownloadedLyrics.lyrics(itemId: id, accountId: accountID) else {
                            continue
                        }
                        withLyrics += 1
                        if lyrics.timing == .word { wordByWord += 1 }
                    }
                }
                print("DOWNLOADPROBE lyrics kept for \(withLyrics) of \(ids.count) songs, \(wordByWord) word by word")
                if thenOffline {
                    var settings = downloads.settings
                    settings.offlineMode = true
                    await downloads.update(settings: settings)
                    print("DOWNLOADPROBE offline mode on")
                }
                // Printed lines reach a log file only when they are flushed, and the tour ends the app right after.
                fflush(stdout)
                guard !session.isFinished else { return }
                showLibrary(.onDevice)
                // The page shown isn't this route's own, so nothing else would say the route is ready.
                try await Task.sleep(for: .seconds(1))
                session.finish(status: "ready")
                return
            case "mix-first", "genre-first", "decade-first":
                let library = try await routeLibrary(accounts, session: session)
                let page = try await collection(route, library: library, accounts: accounts)
                guard !session.isFinished else { return }
                showLibrary(.albums)
                libraryRouter.path.append(page)
                // These pages have no word of their own for the tour: they get the time their songs and covers take.
                try await Task.sleep(for: .seconds(3))
                session.finish(status: "ready")
                return
            case "playlist-first", "artist-first", "album-first", "song-details-first":
                let library = try await routeLibrary(accounts, session: session)
                switch route.name {
                case "playlist-first":
                    showLibrary(.playlists)
                    // `playlist-first:<n>` opens the playlist n places down the list instead.
                    let playlists = try await library.playlists()
                    let place = max(0, Int(route.query) ?? 0)
                    guard playlists.indices.contains(place) else { throw RouteError.empty }
                    let first = playlists[place]
                    guard !session.isFinished else { return }
                    libraryRouter.show(first)
                    // `-SongbirdDebugPlaylistProbe`: reads the playlist as its page does and as a download does, and
                    // tells how many songs each way names an album and more than one artist. Reads only.
                    if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugPlaylistProbe") {
                        Task {
                            func say(_ line: String) {
                                FileHandle.standardError.write(Data(("PLAYLISTPROBE " + line + "\n").utf8))
                            }
                            func tally(_ way: String, _ songs: [LibraryTrack]) {
                                let albums = songs.filter { $0.track.album?.isEmpty == false }.count
                                let featuring = songs.filter { !$0.featuring.isEmpty }.count
                                say(
                                    "\(way): \(songs.count) songs, \(albums) with an album, \(featuring) with featured artists; first: "
                                        + songs.prefix(3).map { "\($0.track.artist)|\($0.track.album ?? "-")" }
                                        .joined(separator: "; "))
                            }
                            do {
                                let page = try await library.playlistPresentation(id: first.id)
                                tally("page", page.detail.entries.map(\.song))
                                let whole = try await library.playlist(id: first.id)
                                tally("download", whole.entries.map(\.song))
                            } catch {
                                say("failed \(error)")
                            }
                        }
                    }
                case "artist-first":
                    showLibrary(.artists)
                    // `artist-first:<artist id>` opens that artist instead, such as one a streamed song credits.
                    if !route.query.isEmpty {
                        libraryRouter.show(ArtistSummary(id: route.query, name: ""))
                    } else {
                        guard let first = try await library.artists(startIndex: 0, limit: 1).artists.first else {
                            throw RouteError.empty
                        }
                        guard !session.isFinished else { return }
                        libraryRouter.show(first)
                    }
                case "album-first":
                    showLibrary(.albums)
                    // `album-first:<n>` opens the album n places down the list instead, to reach one with many tracks.
                    let place = max(0, Int(route.query) ?? 0)
                    guard let first = try await library.albums(startIndex: place, limit: 1).albums.first else {
                        throw RouteError.empty
                    }
                    guard !session.isFinished else { return }
                    libraryRouter.show(first)
                default:
                    showLibrary(.songs)
                    guard let first = try await library.songs(startIndex: 0, limit: 1).songs.first else {
                        throw RouteError.empty
                    }
                    guard !session.isFinished else { return }
                    showDetails(first)
                }
            case "play-first-album", "now-playing-lyrics", "now-playing-artwork", "now-playing-notes",
                "now-playing-queue", "wrong-lyrics", "wrong-song", "play-from", "report-problem", "sleep-timer",
                "driving":
                selectTab(.home)
                let library = try await routeLibrary(accounts, session: session)
                if let destination = route.fixDestination,
                    !AllstarrPresentation.supports(
                        destination.feature, isAllstarr: accounts.currentConnection?.isAllstarr == true,
                        capabilities: accounts.currentCapabilities
                    )
                {
                    session.finish(status: "unsupported")
                    return
                }
                let query = route.query.trimmingCharacters(in: .whitespacesAndNewlines)
                if ["now-playing-lyrics", "now-playing-artwork", "play-first-album"].contains(route.name),
                    !query.isEmpty
                {
                    // `now-playing-lyrics:<song id>` plays one song (kept streaming songs too), to measure real lyrics;
                    // `now-playing-artwork:<song id>` shows its cover;
                    // `play-first-album:<song id>` plays it and stays on Home, for the mini player's lyric line.
                    let track = try await library.playableTrack(id: query)
                    guard !session.isFinished else { return }
                    DebugHitchProbe.startIfRequested()
                    player.play([track], startingAt: 0, context: nil)
                } else if ["wrong-song", "play-from"].contains(route.name), !query.isEmpty {
                    // `wrong-song:<words>` and `play-from:<words>` play the first streamed song that search finds: a
                    // song of the library has no match to correct, so the sheet never opens for it.
                    guard let streamed = await streamedSong(for: query, accounts: accounts) else {
                        throw RouteError.empty
                    }
                    guard !session.isFinished else { return }
                    player.play([streamed.track], startingAt: 0, context: nil)
                } else {
                    guard let first = try await library.albums(startIndex: 0, limit: 1).albums.first else {
                        throw RouteError.empty
                    }
                    let album = try await library.album(id: first.id)
                    guard !session.isFinished else { return }
                    guard !album.tracks.isEmpty else { throw RouteError.empty }
                    player.play(
                        album.tracks.map(\.track), startingAt: 0,
                        context: QueueContext(kind: .album, id: album.id, title: album.summary.title))
                }
                while !session.isFinished {
                    switch player.status {
                    case .playing: break
                    case .failed, .idle: throw RouteError.playback
                    default:
                        try await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    break
                }
                guard !session.isFinished else { return }
                // What happens at the end of a song: `-SongbirdDebugRepeat off|one|all`, `-SongbirdDebugCrossfade on|off`
                // (both are remembered between launches), and `-SongbirdDebugEndIn <seconds>`, which jumps to that
                // long before the playing song's end. `-SongbirdDebugShuffle on|off` turns the button on or off.
                let arguments = ProcessInfo.processInfo.arguments
                if let flag = arguments.firstIndex(of: "-SongbirdDebugRepeat"), arguments.indices.contains(flag + 1) {
                    player.setRepeat(["all": .all, "one": .one][arguments[flag + 1]] ?? .off)
                }
                if let flag = arguments.firstIndex(of: "-SongbirdDebugShuffle"), arguments.indices.contains(flag + 1) {
                    player.setShuffle(arguments[flag + 1] == "on")
                }
                if let flag = arguments.firstIndex(of: "-SongbirdDebugCrossfade"), arguments.indices.contains(flag + 1)
                {
                    player.update(crossfadeEnabled: arguments[flag + 1] == "on")
                }
                if let flag = arguments.firstIndex(of: "-SongbirdDebugEndIn"), arguments.indices.contains(flag + 1),
                    let seconds = TimeInterval(arguments[flag + 1]), let duration = player.duration
                {
                    player.seek(to: max(0, duration - seconds))
                }
                // `-SongbirdDebugDropNextAt <seconds>`: that long before the song's end, the prepared next song is
                // thrown away as a change of streaming quality does, to see what replacing it that late costs.
                // `-SongbirdDebugRecheckAt <seconds>`: the app looks for its server again then, as it does when the
                // network changes, which must leave the prepared song alone.
                for name in ["-SongbirdDebugDropNextAt", "-SongbirdDebugRecheckAt"] {
                    guard let flag = arguments.firstIndex(of: name), arguments.indices.contains(flag + 1),
                        let seconds = TimeInterval(arguments[flag + 1])
                    else { continue }
                    Task { @MainActor in
                        let song = player.currentTrack?.id
                        while !Task.isCancelled, player.currentTrack?.id == song {
                            if let duration = player.duration, player.position >= duration - seconds {
                                if name == "-SongbirdDebugDropNextAt" {
                                    player.update(quality: player.qualitySettings)
                                } else if let account = accounts.accounts.first(where: {
                                    $0.id == accounts.currentAccountId
                                }) {
                                    await accounts.refresh(account, quietly: true)
                                }
                                return
                            }
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                    }
                }
                if route.fixDestination != nil {
                    guard let track = player.currentTrack else { throw RouteError.playback }
                    showDetails(LibraryTrack(track: track))
                } else if route.name != "play-first-album" {
                    showNowPlaying()
                }
            default:
                session.finish(status: "unsupported")
                return
            }
            try Task.checkCancellation()
            session.applied()
        } catch {
            session.finish(status: "failed \(error)")
        }
    }

    /// The first streamed song that the services' search finds.
    @MainActor
    private static func streamedSong(for words: String, accounts: AccountManager) async -> LibraryTrack? {
        guard let connection = accounts.currentConnection else { return nil }
        let capabilities = accounts.currentCapabilities
        let (songs, found) = AsyncStream<LibraryTrack>.makeStream()
        let search = Task {
            await AllstarrSearchStream(connection: connection).search(words, capabilities: capabilities) { update in
                guard case .snapshot(let snapshot) = update else { return }
                for case .song(let song) in snapshot.items where song.id.hasPrefix("ext-") { found.yield(song) }
            }
            found.finish()
        }
        defer { search.cancel() }
        for await song in songs { return song }
        return nil
    }

    @MainActor
    private static func routeLibrary(
        _ accounts: AccountManager, session: UITestRouteSession
    ) async throws -> any MusicLibraryClient {
        // The account's own connection, so the routes also run on a Subsonic server (`--subsonic-demo`).
        while accounts.currentMusicConnection == nil, !session.isFinished {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let connection = accounts.currentMusicConnection, !session.isFinished else { throw RouteError.connection }
        return connection.musicLibrary
    }

    /// `mix-first:<n>` is the listener's nth mix, allstarr's or the one the app makes itself; `genre-first:<name>` and
    /// `decade-first:<first year>` are what they say, or a genre and a decade most libraries have.
    @MainActor
    private static func collection(
        _ route: Route, library: any MusicLibraryClient, accounts: AccountManager
    ) async throws -> AnyHashable {
        switch route.name {
        case "genre-first":
            let name = route.query.isEmpty ? try await library.musicGenres(matching: "").first : route.query
            guard let name else { throw RouteError.empty }
            return MusicGenre(name: name)
        case "decade-first":
            return Decade(startYear: Int(route.query) ?? 2010)
        default:
            let place = max(0, Int(route.query) ?? 0)
            if let connection = accounts.currentConnection, accounts.currentCapabilities?.supports(.mixes) == true {
                let service = AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
                let mixes = try await service.mixes().filter { $0.state == .ready && $0.itemCount > 0 }
                guard mixes.indices.contains(place) else { throw RouteError.empty }
                let songs = try await service.mixItems(mixId: mixes[place].id)
                return Mix(
                    id: mixes[place].id, title: mixes[place].name, reason: mixes[place].description, tracks: songs,
                    coverURLs: MixPresentation.mosaicCovers(songs.compactMap(\.artworkURL)))
            }
            let mixes = try await library.homeMixes()
            guard mixes.indices.contains(place) else { throw RouteError.empty }
            return mixes[place]
        }
    }

    private enum RouteError: Error {
        case empty, connection, playback
    }

    private static func resetStorage() throws {
        let files = FileManager.default
        let database = try files.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: false
        ).appending(path: "Database", directoryHint: .isDirectory)
        // Removing the directory also removes SQLite's WAL and shared-memory files.
        if files.fileExists(atPath: database.path(percentEncoded: false)) {
            try files.removeItem(at: database)
        }

        let status = SecItemDelete(
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "me.joshpatra.songbird.tokens",
            ] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ResetError.keychain
        }
        guard let bundleID = Bundle.main.bundleIdentifier else { throw ResetError.bundleIdentifier }
        UserDefaults.standard.removePersistentDomain(forName: bundleID)
    }

    private enum ResetError: Error {
        case keychain
        case bundleIdentifier
    }
}

/// Holds the launch screen until the optional tour sign-in finishes.
struct UITestLaunchGate<Content: View>: View {
    @Environment(AccountManager.self) private var accounts
    @State private var isReady = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if isReady { content() } else { Color(.systemBackground) }
        }
        .task {
            await UITestSupport.prepareLaunch(accounts: accounts)
            isReady = true
        }
    }
}

/// Coordinates data-loading callbacks with the launch route and its deadline.
@MainActor
final class UITestRouteSession {
    static let shared = UITestRouteSession()
    private var route: UITestSupport.Route?
    private var screen = ""
    private var loadedScreens: Set<String> = []
    private var isApplied = false
    private(set) var isFinished = false
    private var deadlineTask: Task<Void, Never>?

    func begin() -> UITestSupport.Route? {
        guard route == nil, let requested = UITestSupport.route else { return nil }
        route = requested
        screen = requested.screen
        deadlineTask = Task {
            // A song by id may be a streaming one, which allstarr fetches before the first byte (about 7 s).
            let searchesSong =
                ["now-playing-lyrics", "now-playing-artwork", "play-first-album"].contains(requested.name)
                && !requested.query.isEmpty
            // The services are searched, the song found is streamed, and then its matches load.
            let searchesMatch = ["wrong-song", "play-from"].contains(requested.name) && !requested.query.isEmpty
            // Lyric search also waits for the lyrics services, which take one to three seconds after a pause.
            let asksServices = requested.name == "search-lyrics"
            let probes = requested.name == "follow-probe"
            // A whole album comes down before the route is ready, converted first when a smaller quality is asked.
            let downloads = ["download-album", "download-playlist"].contains(requested.name)
            do {
                try await Task.sleep(
                    for: .seconds(
                        downloads
                            ? 400
                            : requested.name == "wrong-lyrics"
                                ? 15
                                : searchesMatch ? 50 : searchesSong ? 30 : asksServices || probes ? 20 : 8))
            } catch { return }
            finish(status: "timeout")
        }
        return requested
    }

    func expect(_ screen: String) { self.screen = screen }

    func applied() {
        isApplied = true
        completeIfLoaded()
    }

    func loaded(_ screen: String) {
        loadedScreens.insert(screen)
        completeIfLoaded()
    }

    func finish(status: String) {
        guard !isFinished, let route else { return }
        isFinished = true
        deadlineTask?.cancel()
        // The phone has no marker reader; the console shows how a route ended.
        print("ROUTE \(route.name) \(status)")
        if status == "ready" {
            DebugAutoScroll.startIfRequested()
            DebugSidebarSwitch.startIfRequested()
        }
        Task { await UITestSupport.writeMarker(route: route, status: status) }
    }

    private func completeIfLoaded() {
        if isApplied, loadedScreens.contains(screen) { finish(status: "ready") }
    }
}

private struct UITestRouteLoaded: ViewModifier {
    let screen: String
    let isLoaded: Bool

    func body(content: Content) -> some View {
        content.onChange(of: isLoaded, initial: true) {
            if isLoaded { UITestRouteSession.shared.loaded(screen) }
        }
    }
}

/// fixture-library-choice: the one-time music library question over three generic libraries.
struct DebugMusicLibraryChoiceScreen: View {
    private let libraries = [
        MusicLibrary(id: "music", name: "Music"),
        MusicLibrary(id: "family", name: "Family music"),
        MusicLibrary(id: "audiobooks", name: "Audiobooks"),
    ]

    var body: some View {
        Color(.systemBackground)
            .ignoresSafeArea()
            .sheet(isPresented: .constant(true)) {
                MusicLibraryChoiceSheet(libraries: libraries) { _ in }
            }
    }
}

extension View {
    /// Reports a tour destination only after its own loading state completes.
    func debugRouteLoaded(_ screen: String, when isLoaded: Bool = true) -> some View {
        modifier(UITestRouteLoaded(screen: screen, isLoaded: isLoaded))
    }
}
#endif
