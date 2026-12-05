import AllstarrAPI
import SongbirdModels
import Foundation
import ServerKit
import Testing

@Suite(.patientLimit)
struct RankedSearchSnapshotTests {
    @Test func snapshotsDecodeEveryFieldWithoutChangingServerOrder() async throws {
        let probe = RankedSearchProbe()
        let server = ServerTestSession { request in
            let body = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : Self.completeSnapshot + "\n"
            return (try rankedTestResponse(request), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        let snapshot = try #require(await probe.snapshots.first)
        #expect(snapshot.revision == 7)
        #expect(snapshot.done)
        #expect(snapshot.providers == ["library", "one", "two"])
        #expect(snapshot.late == ["slow"])
        #expect(snapshot.top?.id == "album-top")
        #expect(snapshot.items.map(\.id) == ["playlist-last", "song-song", "album-album", "artist-artist"])
        #expect(snapshot.sections.songs.map(\.id) == ["song-z-song", "song-a-song"])
        #expect(snapshot.sections.albums.map(\.id) == ["album-z-album", "album-a-album"])
        #expect(snapshot.sections.artists.map(\.id) == ["artist-z-artist", "artist-a-artist"])
        #expect(snapshot.sections.playlists.map(\.id) == ["playlist-z-playlist", "playlist-a-playlist"])
        guard case .song(let song) = snapshot.items[1] else {
            Issue.record("Expected the server's second item to remain a song")
            return
        }
        #expect(song.track.title == "Moon")
        #expect(song.track.artist == "Artist & Guest")
        #expect(song.track.albumId == "album")
        #expect(song.track.trackNumber == 2)
        #expect(song.track.discNumber == 1)
        #expect(song.track.duration == 120)
        #expect(song.track.trackGain == -3.5)
        #expect(song.track.container == "flac")
        #expect(song.track.bitrate == 900_000)
        #expect(song.track.artworkURL != nil)
        #expect(song.playCount == 0)
        #expect(song.isFavorite)
        #expect(song.featuring == ["Guest"])
        let top = try #require(snapshot.top)
        guard case .album(let album) = top else {
            Issue.record("Expected the top album")
            return
        }
        #expect(album.year == 2024)
        #expect(album.dateAdded != nil)
        #expect(await probe.batches == 0)
        #expect(await probe.finished == 1)
    }

    @Test func missingCollectionsDefaultToEmptyAndUnknownTypesAreSkipped() async throws {
        let probe = RankedSearchProbe()
        let body = #"""
        {"revision":1}
        {"revision":2,"top":{"Id":"future-top","Type":"FutureType"},"items":[{"Id":"future","Type":"FutureType","score":999},{"Id":"video","Type":"MusicVideo"},{"Id":"missing-type"},{"Id":"","Type":"Audio"},{"Id":"known","Type":"Audio","Name":"Moon"}],"sections":{"songs":[{"Id":"unknown","Type":"NewSongType"},{"Id":"known","Type":"Audio","Name":"Moon"}]}}
        {"revision":3,"done":true,"providers":null,"late":null,"top":null,"items":null,"sections":null}
        """# + "\n"
        let server = ServerTestSession { request in
            let responseBody = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : body
            return (try rankedTestResponse(request), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        let snapshots = await probe.snapshots
        #expect(snapshots.count == 3)
        #expect(snapshots.first == RankedSearchSnapshot(revision: 1))
        let second = try #require(snapshots.dropFirst().first)
        #expect(second.top == nil)
        #expect(second.items.map(\.id) == ["song-known"])
        #expect(second.sections.songs.map(\.id) == ["song-known"])
        #expect(second.sections.albums.isEmpty)
        #expect(second.sections.artists.isEmpty)
        #expect(second.sections.playlists.isEmpty)
        #expect(snapshots.last == RankedSearchSnapshot(revision: 3, done: true))
    }

    @Test func theStreamRejectsStaleRevisionsAndEmitsDoneBeforeEnding() async {
        let probe = RankedSearchProbe()
        let body = #"""
        {"revision":2,"items":[{"Id":"first","Type":"Audio","Name":"Moon"}]}
        {"revision":1,"top":{"Id":"stale","Type":"Audio","Name":"Moon"}}
        {"revision":2,"items":[{"Id":"repeated","Type":"Audio","Name":"Moon"}]}
        {"revision":3,"done":true,"late":["slow"],"items":[{"Id":"final","Type":"Audio","Name":"Moon"}]}
        invalid after done
        """# + "\n"
        let server = ServerTestSession { request in
            let responseBody = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : body
            return (try rankedTestResponse(request), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.snapshots.map(\.revision) == [2, 3])
        #expect(await probe.snapshots.last?.items.map(\.id) == ["song-final"])
        #expect(await probe.snapshots.last?.late == ["slow"])
        #expect(await probe.serviceEvents == ["snapshot-2", "snapshot-3", "finished"])
    }

    @Test func aDoneSnapshotEndsAnOpenStream() async {
        let chunks = AsyncThrowingStream<Data, any Error>.makeStream()
        let probe = RankedSearchProbe()
        let server = ServerTestSession.streaming { request in
            if request.url?.path(percentEncoded: false) == "/Items" {
                return try rankedTestReply(request, body: #"{"Items":[]}"#)
            }
            return (try rankedTestResponse(request), chunks.stream)
        }
        defer {
            chunks.continuation.finish()
            withExtendedLifetime(server) {}
        }
        chunks.continuation.yield(Data((#"{"revision":1,"done":true,"late":["slow"]}"# + "\n").utf8))
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.snapshots == [RankedSearchSnapshot(revision: 1, done: true, late: ["slow"])])
        #expect(await probe.finished == 1)
    }

    @Test func anOpenRankedStreamStopsAtTheClientDeadline() async {
        let chunks = AsyncThrowingStream<Data, any Error>.makeStream()
        let probe = RankedSearchProbe()
        let server = ServerTestSession.streaming { request in
            if request.url?.path(percentEncoded: false) == "/Items" {
                return try rankedTestReply(request, body: #"{"Items":[]}"#)
            }
            return (try rankedTestResponse(request), chunks.stream)
        }
        defer {
            chunks.continuation.finish()
            withExtendedLifetime(server) {}
        }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session, streamDuration: .milliseconds(50))
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        #expect(await probe.snapshots.isEmpty)
        #expect(await probe.finished == 1)
    }

    @Test func replacementsPinTheFirstTopAndDeduplicateUnderlyingIDs() {
        let top = Self.song("shared")
        let replacementTop = Self.song("replacement")
        let first = Self.song("first")
        let second = Self.song("second")
        let sameServerID = SearchHit.album(AlbumSummary(id: "shared", title: "Moon", artist: "Artist"))
        var state = RankedSearchResults()
        #expect(state.snapshot == nil)
        #expect(state.results == SearchResults(top: nil, merged: []))
        let acceptedFirst = state.receive(RankedSearchSnapshot(revision: 1, top: top, items: [first, top, sameServerID, first, second]))
        #expect(acceptedFirst)
        #expect(state.results == SearchResults(top: top, merged: [top, first, second]))

        let replacement = RankedSearchSnapshot(
            revision: 2, done: true, top: replacementTop, items: [second, replacementTop, second],
            sections: RankedSearchSections(songs: [replacementTop, second])
        )
        let acceptedReplacement = state.receive(replacement)
        #expect(acceptedReplacement)
        #expect(state.snapshot == replacement)
        #expect(state.results == SearchResults(top: top, merged: [top, second, replacementTop]))
        #expect(state.snapshot?.sections.songs == [replacementTop, second])
        let acceptedEmpty = state.receive(RankedSearchSnapshot(revision: 3))
        #expect(acceptedEmpty)
        #expect(state.results == SearchResults(top: top, merged: [top]))
    }

    @Test func onlyANewerRevisionCanChooseTheFirstNonNilTop() {
        let first = Self.song("first")
        let other = Self.song("other")
        var state = RankedSearchResults()
        let acceptedInitial = state.receive(RankedSearchSnapshot(revision: 4, items: [first]))
        #expect(acceptedInitial)
        #expect(state.results.top == nil)
        let acceptedStale = state.receive(RankedSearchSnapshot(revision: 3, top: other))
        let acceptedRepeated = state.receive(RankedSearchSnapshot(revision: 4, top: other))
        #expect(!acceptedStale)
        #expect(!acceptedRepeated)
        #expect(state.snapshot == RankedSearchSnapshot(revision: 4, items: [first]))
        #expect(state.results == SearchResults(top: nil, merged: [first]))
        let acceptedFirstTop = state.receive(RankedSearchSnapshot(revision: 5, top: first))
        let acceptedLaterTop = state.receive(RankedSearchSnapshot(revision: 6, top: other, items: [other]))
        #expect(acceptedFirstTop)
        #expect(acceptedLaterTop)
        #expect(state.results == SearchResults(top: first, merged: [first, other]))
    }

    @Test func snapshotSourcesFallBackToTheLibraryWithoutChangingServerOrder() async throws {
        let probe = RankedSearchProbe()
        let body = #"""
        {"revision":1,"top":{"Id":"ext-top","Type":"MusicArtist","Name":"Moon","source":"one","sourceName":"One Music"},"items":[{"Id":"ext-b","Type":"MusicArtist","Name":"Moon","source":"two"},{"Id":"mine","Type":"MusicArtist","Name":"Moon"},{"Id":"ext-top","Type":"MusicArtist","Name":"Moon","source":"one"},{"Id":"ext-unknown","Type":"MusicAlbum","Name":"Moon"},{"Id":"listed","Type":"MusicAlbum","Name":"Moon","source":"jellyfin"}],"sections":{"artists":[{"Id":"mine","Type":"MusicArtist","Name":"Moon"},{"Id":"ext-b","Type":"MusicArtist","Name":"Moon","source":"two"}],"albums":[{"Id":"ext-section","Type":"MusicAlbum","Name":"Moon","source":"two"}]}}
        {"revision":2,"done":true,"items":[{"Id":"ext-c","Type":"Audio","Name":"Moon","source":"two"}]}
        """# + "\n"
        let server = ServerTestSession { request in
            let responseBody = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : body
            return (try rankedTestResponse(request), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.libraryCapabilities) { await probe.receive($0) }

        let snapshots = await probe.snapshots
        let first = try #require(snapshots.first)
        #expect(first.top?.id == "artist-ext-top")
        #expect(first.items.map(\.id) == ["artist-ext-b", "artist-mine", "artist-ext-top", "album-ext-unknown", "album-listed"])
        #expect(first.sections.artists.map(\.id) == ["artist-mine", "artist-ext-b"])
        #expect(first.sources == [
            "artist-ext-top": SearchResultSource(id: "one", name: "One Music"),
            "artist-ext-b": SearchResultSource(id: "two"),
            "artist-mine": SearchResultSource(id: "jellyfin", name: "Jellyfin"),
            "album-listed": SearchResultSource(id: "jellyfin"),
            "album-ext-section": SearchResultSource(id: "two"),
        ])

        // The pinned top keeps its source after later revisions leave it out; the merged order stays the server's.
        var state = RankedSearchResults()
        for snapshot in snapshots { state.receive(snapshot) }
        #expect(state.results.merged.map(\.id) == ["artist-ext-top", "song-ext-c"])
        #expect(state.results.sources["artist-ext-top"] == SearchResultSource(id: "one", name: "One Music"))
        #expect(state.results.sources["song-ext-c"] == SearchResultSource(id: "two"))
    }

    /// A library artist linked to service artists by songs lists them in `alsoOn`, even when its own source is
    /// the library's fallback; repeats, its own source, blanks and malformed entries are dropped.
    @Test func linkedServicesTravelWithTheirResult() async throws {
        let probe = RankedSearchProbe()
        let body = #"""
        {"revision":1,"done":true,"items":[{"Id":"mine","Type":"MusicArtist","Name":"Moon","alsoOn":[{"source":"deezer","sourceName":"Deezer","id":"ext-deezer-artist-1"},{"source":"jellyfin"},{"source":"deezer"},{"source":""},7,{"source":"apple","sourceName":"Apple Music"}]},{"Id":"ext-b","Type":"MusicArtist","Name":"Moon","source":"two","alsoOn":"bad","namesakes":[{"id":"mine","name":"Moon"},{"name":"no id"},3]}]}
        """# + "\n"
        let server = ServerTestSession { request in
            let responseBody = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : body
            return (try rankedTestResponse(request), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.libraryCapabilities) { await probe.receive($0) }

        let snapshot = try #require(await probe.snapshots.first)
        #expect(snapshot.items.map(\.id) == ["artist-mine", "artist-ext-b"])
        #expect(snapshot.sources["artist-mine"] == SearchResultSource(id: "jellyfin", name: "Jellyfin", alsoOn: [
            SearchResultSource(id: "deezer", name: "Deezer", itemID: "ext-deezer-artist-1"),
            SearchResultSource(id: "apple", name: "Apple Music"),
        ]))
        // An unjoined service artist names the library artist it may be.
        #expect(snapshot.sources["artist-ext-b"] == SearchResultSource(
            id: "two", namesakes: [SearchNamesake(id: "mine", name: "Moon")]
        ))
    }

    /// The top match and its place in the list each carry part of the item's source; together they are complete.
    @Test func theTopMatchAndItsListEntryCombineTheirSources() async throws {
        let probe = RankedSearchProbe()
        let body = #"""
        {"revision":1,"done":true,"top":{"Id":"mine","Type":"MusicArtist","Name":"Moon"},"items":[{"Id":"mine","Type":"MusicArtist","Name":"Moon","source":"allstarr","sourceName":"Allstarr","alsoOn":[{"source":"jellyfin","sourceName":"Jellyfin","id":"mine"},{"source":"deezer","id":"ext-deezer-artist-1"}]},{"Id":"ext-b","Type":"MusicArtist","Name":"Moon","source":"two"}],"sections":{"artists":[{"Id":"ext-b","Type":"MusicArtist","Name":"Moon","source":"two","sourceName":"Two"}]}}
        """# + "\n"
        let server = ServerTestSession { request in
            let responseBody = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : body
            return (try rankedTestResponse(request), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.libraryCapabilities) { await probe.receive($0) }

        let snapshot = try #require(await probe.snapshots.first)
        #expect(snapshot.sources["artist-mine"] == SearchResultSource(id: "allstarr", name: "Allstarr", alsoOn: [
            SearchResultSource(id: "jellyfin", name: "Jellyfin", itemID: "mine"),
            SearchResultSource(id: "deezer", itemID: "ext-deezer-artist-1"),
        ]))
        #expect(snapshot.sources["artist-ext-b"] == SearchResultSource(id: "two", name: "Two"))
    }

    /// The reverse: the top copy has the links but no source of its own; the list copy brings the source alone.
    @Test func aServerSourceReplacingTheLibraryFallbackKeepsTheFallbacksLinks() async throws {
        let probe = RankedSearchProbe()
        let body = #"""
        {"revision":1,"done":true,"top":{"Id":"mine","Type":"MusicArtist","Name":"Moon","alsoOn":[{"source":"deezer","id":"ext-deezer-artist-1"}],"namesakes":[{"id":"ext-b","name":"Moon"}]},"items":[{"Id":"mine","Type":"MusicArtist","Name":"Moon","source":"allstarr","sourceName":"Allstarr"}]}
        """# + "\n"
        let server = ServerTestSession { request in
            let responseBody = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : body
            return (try rankedTestResponse(request), Data(responseBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.libraryCapabilities) { await probe.receive($0) }

        let snapshot = try #require(await probe.snapshots.first)
        #expect(snapshot.sources["artist-mine"] == SearchResultSource(
            id: "allstarr", name: "Allstarr", alsoOn: [SearchResultSource(id: "deezer", itemID: "ext-deezer-artist-1")],
            namesakes: [SearchNamesake(id: "ext-b", name: "Moon")]
        ))
    }

    @Test func oldSnapshotsWithoutSourcesLabelNothingWhenTheLibraryIsUndescribed() async throws {
        let probe = RankedSearchProbe()
        let server = ServerTestSession { request in
            let body = request.url?.path(percentEncoded: false) == "/Items" ? #"{"Items":[]}"# : Self.completeSnapshot + "\n"
            return (try rankedTestResponse(request), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        await AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
            .search("moon", capabilities: Self.capabilities) { await probe.receive($0) }

        let snapshot = try #require(await probe.snapshots.first)
        #expect(snapshot.items.map(\.id) == ["playlist-last", "song-song", "album-album", "artist-artist"])
        #expect(snapshot.sources.isEmpty)
    }

    @Test func theLegacyAccumulatorIgnoresRankedSnapshots() {
        let requestID = UUID()
        let library = Self.song("library")
        var legacy = SearchStreamResults(requestID: requestID)
        legacy.receive(.library(SearchResults(top: library, merged: [library])), requestID: requestID)
        let acceptedSnapshot = legacy.receive(.snapshot(RankedSearchSnapshot(revision: 1, top: Self.song("ranked"))), requestID: requestID)
        #expect(!acceptedSnapshot)
        #expect(legacy.results == SearchResults(top: library, merged: [library]))
    }

    @Test(arguments: [false, true])
    func rankedCapabilityWorksIndependentlyAndSearchesAlongsideTheScopedLibrary(legacyEnabled: Bool) async throws {
        let gate = RankedLibraryGate()
        let probe = RankedSearchProbe()
        let server = ServerTestSession.streaming { request in
            await probe.record(request)
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if url.path(percentEncoded: false) == "/Items" {
                #expect(query.contains(URLQueryItem(name: "allstarrScope", value: "library")))
                await gate.wait()
                return try rankedTestReply(request, body: #"{"Items":[]}"#)
            }
            #expect(request.httpMethod == "GET")
            #expect(url.path(percentEncoded: false) == "/allstarr/v1/search")
            #expect(query.contains(URLQueryItem(name: "shape", value: "ranked")))
            #expect(query.contains(URLQueryItem(name: "q", value: "moon")))
            #expect(query.contains(URLQueryItem(name: "limit", value: "12")))
            #expect(query.contains(URLQueryItem(name: "types", value: "Audio,MusicAlbum,MusicArtist,Playlist")))
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/x-ndjson")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "search-token")
            #expect(request.value(forHTTPHeaderField: AllstarrHeaders.titleMarkers) == AllstarrHeaders.titleMarkersNone)
            return try rankedTestReply(request, body: #"{"revision":1,"done":true}"# + "\n")
        }
        let capabilities = AllstarrCapabilities(
            serverVersion: "test", apiVersion: 1, features: ["searchStreamRanked": true, "searchStreamRankedLibrary": true, "searchStream": legacyEnabled]
        )
        let search = AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
        let task = Task { await search.search("moon", limit: 12, capabilities: capabilities) { await probe.receive($0) } }
        await probe.waitFor(snapshots: 1, requests: 2)
        #expect(await probe.libraries == 0)
        await gate.open()
        await task.value
        withExtendedLifetime(server) {}
        #expect(await probe.libraries == 1)
        #expect(await probe.batches == 0)
    }

    @Test(arguments: ["m", "é", " 🎶 "])
    func aSingleSearchableCharacterOnlySearchesTheScopedLibrary(term: String) async {
        let probe = RankedSearchProbe()
        let server = ServerTestSession { request in
            await probe.record(request)
            return (try rankedTestResponse(request), Data(#"{"Items":[]}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let search = AllstarrSearchStream(connection: rankedTestConnection(server), session: server.session)
        #expect(!search.streamsServices(for: term, capabilities: Self.capabilities))
        await search.search(term, capabilities: Self.capabilities) { await probe.receive($0) }
        let requests = await probe.requests
        #expect(requests.count == 1)
        #expect(requests.first?.url?.path(percentEncoded: false) == "/Items")
        #expect(requests.first?.url?.absoluteString.contains("allstarrScope=library") == true)
        #expect(await probe.snapshots.isEmpty)
    }

    @Test func plainJellyfinIgnoresTheRankedCapability() async {
        let probe = RankedSearchProbe()
        let server = ServerTestSession { request in
            await probe.record(request)
            return (try rankedTestResponse(request), Data(#"{"Items":[]}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let search = AllstarrSearchStream(connection: rankedTestConnection(server, isAllstarr: false), session: server.session)
        #expect(!search.streamsServices(for: "moon", capabilities: Self.capabilities))
        await search.search("moon", capabilities: Self.capabilities) { await probe.receive($0) }
        #expect(await probe.requests.count == 1)
        #expect(await probe.requests.first?.url?.absoluteString.contains("allstarrScope") == false)
        #expect(await probe.snapshots.isEmpty)
    }

    private static let capabilities = AllstarrCapabilities(serverVersion: "test", apiVersion: 1, features: ["searchStreamRanked": true, "searchStreamRankedLibrary": true])
    private static let libraryCapabilities = AllstarrCapabilities(
        serverVersion: "test", apiVersion: 1, features: ["searchStreamRanked": true, "searchStreamRankedLibrary": true],
        library: .init(id: "jellyfin", name: "Jellyfin", iconUrl: "/allstarr/v1/providers/jellyfin/icon", glyphUrl: nil)
    )

    private static func song(_ id: String) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: "Moon", artist: "Artist")))
    }

    private static let completeSnapshot = #"""
    {
      "revision":7,"done":true,"providers":["library","one","two"],"late":["slow"],
      "top":{"Id":"top","Type":"MusicAlbum","Name":"Moon","AlbumArtist":"Artist","ProductionYear":2024,"DateCreated":"2026-11-03T10:22:33.1234567Z","score":0.5},
      "items":[
        {"Id":"last","Type":"Playlist","Name":"Unrelated","score":-1},
        {
          "Id":"song","Type":"Audio","Name":"Moon","Artists":["Artist","Guest"],"AlbumArtist":"Artist",
          "AlbumArtists":[{"Id":"artist","Name":"Artist"}],"ArtistItems":[{"Id":"artist","Name":"Artist"}],
          "Album":"Moon","AlbumId":"album","ImageTags":{"Primary":"cover"},"AlbumPrimaryImageTag":"album-cover",
          "RunTimeTicks":1200000000,"IndexNumber":2,"ParentIndexNumber":1,"NormalizationGain":-3.5,
          "Container":"flac","MediaSources":[{"Bitrate":900000}],"UserData":{"PlayCount":0,"IsFavorite":true},"score":0
        },
        {"Id":"album","Type":"MusicAlbum","Name":"Moon","score":1000},
        {"Id":"artist","Type":"MusicArtist","Name":"Moon","UserData":{"PlayCount":999},"score":2000}
      ],
      "sections":{
        "songs":[
          {"Id":"z-song","Type":"Audio","Name":"Zebra","UserData":{"PlayCount":0},"score":1},
          {"Id":"a-song","Type":"Audio","Name":"Moon","UserData":{"PlayCount":100},"score":2}
        ],
        "albums":[
          {"Id":"z-album","Type":"MusicAlbum","Name":"Zebra","score":1},
          {"Id":"a-album","Type":"MusicAlbum","Name":"Moon","score":2}
        ],
        "artists":[
          {"Id":"z-artist","Type":"MusicArtist","Name":"Zebra","score":1},
          {"Id":"a-artist","Type":"MusicArtist","Name":"Moon","score":2}
        ],
        "playlists":[
          {"Id":"z-playlist","Type":"Playlist","Name":"Zebra","score":1},
          {"Id":"a-playlist","Type":"Playlist","Name":"Moon","score":2}
        ]
      },
      "future":{"ignored":true}
    }
    """#.replacingOccurrences(of: "\n", with: "")
}

private actor RankedSearchProbe {
    private(set) var requests: [URLRequest] = []
    private(set) var snapshots: [RankedSearchSnapshot] = []
    private(set) var libraries = 0
    private(set) var batches = 0
    private(set) var finished = 0
    private(set) var serviceEvents: [String] = []
    private var waiters: [(snapshots: Int, requests: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func record(_ request: URLRequest) {
        requests.append(request)
        resumeWaiters()
    }

    func receive(_ update: AllstarrSearchStream.Update) {
        switch update {
        case .library: libraries += 1
        case .batch: batches += 1
        case .snapshot(let snapshot):
            snapshots.append(snapshot)
            serviceEvents.append("snapshot-\(snapshot.revision)")
        case .finished:
            finished += 1
            serviceEvents.append("finished")
        }
        resumeWaiters()
    }

    func waitFor(snapshots: Int = 0, requests: Int = 0) async {
        await withCheckedContinuation { continuation in
            waiters.append((snapshots, requests, continuation))
            resumeWaiters()
        }
    }

    private func resumeWaiters() {
        waiters.removeAll { waiter in
            guard snapshots.count >= waiter.snapshots, requests.count >= waiter.requests else { return false }
            waiter.continuation.resume()
            return true
        }
    }
}

private actor RankedLibraryGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }
}

private func rankedTestConnection(_ server: ServerTestSession, isAllstarr: Bool = true) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: server.address, authorization: "search-token", deviceId: "device", userId: "user", isAllstarr: isAllstarr
    )
}

private func rankedTestResponse(_ request: URLRequest) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    let contentType = url.path(percentEncoded: false) == "/Items" ? "application/json" : "application/x-ndjson"
    return try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType]))
}

private func rankedTestReply(
    _ request: URLRequest, body: String
) throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
    (try rankedTestResponse(request), AsyncThrowingStream { continuation in
        continuation.yield(Data(body.utf8))
        continuation.finish()
    })
}

struct RankedSearchLibraryGateTests {
    @Test func rankedSearchNeedsTheLibraryFlagToo() {
        let servicesOnly = AllstarrCapabilities(
            serverVersion: "test", apiVersion: 1, features: ["searchStreamRanked": true, "searchStream": true]
        )
        let withLibrary = AllstarrCapabilities(
            serverVersion: "test", apiVersion: 1,
            features: ["searchStreamRanked": true, "searchStreamRankedLibrary": true, "searchStream": true]
        )
        #expect(!servicesOnly.usesRankedSearch)
        #expect(withLibrary.usesRankedSearch)
    }
}
