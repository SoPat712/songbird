import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

struct JellyfinLibraryPagingTests {
    @Test func backwardLetterAdjustmentSkipsAMissingSection() throws {
        let sections = ["A", "B", "D", "F", "#"]
        let backward = try #require(
            LetterIndexNavigation.target(
                for: "C", in: sections, backwards: true, startsAtBeginning: true
            ))
        #expect(backward.letter == "B")
        let forward = try #require(LetterIndexNavigation.target(for: "C", in: sections, startsAtBeginning: true))
        #expect(forward.letter == "D")
    }

    @Test func letterAdjustmentStopsAtTheAvailableEnds() throws {
        let first = try #require(
            LetterIndexNavigation.target(
                for: "A", in: ["D", "F"], backwards: true, startsAtBeginning: true
            ))
        #expect(first.letter == "D")
        let last = try #require(LetterIndexNavigation.target(for: "#", in: ["D", "F"], startsAtBeginning: true))
        #expect(last.letter == "F")
        #expect(LetterIndexNavigation.target(for: "A", in: [], startsAtBeginning: true) == nil)
    }

    @Test func onlyTheWholeListsFirstSectionUsesThePageHeader() throws {
        let beginning = try #require(LetterIndexNavigation.target(for: "C", in: ["C", "D"], startsAtBeginning: true))
        #expect(beginning.usesHeaderAnchor)
        let later = try #require(LetterIndexNavigation.target(for: "D", in: ["C", "D"], startsAtBeginning: true))
        #expect(!later.usesHeaderAnchor)
        let window = try #require(LetterIndexNavigation.target(for: "M", in: ["M", "N"], startsAtBeginning: false))
        #expect(window.letter == "M")
        #expect(!window.usesHeaderAnchor)
    }

    private func connection() -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!,
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device-1", userId: "user-1", isAllstarr: false
        )
    }

    /// What is known of a title list is kept per address, so each test has its own.
    private func freshConnection() throws -> JellyfinConnection {
        JellyfinConnection(
            baseURL: try #require(URL(string: "https://\(UUID().uuidString.lowercased()).example/jellyfin")),
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device-1", userId: "user-1", isAllstarr: false
        )
    }

    /// Answers like a server whose songs are these, already in its order by name.
    private func titleListTransport(_ titles: [String]) -> LibraryPagingTransport {
        LibraryPagingTransport { request, _ in
            let query = try pagingQuery(request)
            let start = try #require(query["startIndex"]?.first.flatMap(Int.init))
            let limit = try #require(query["limit"]?.first.flatMap(Int.init))
            let items = titles.enumerated().dropFirst(start).prefix(limit).map {
                ["Id": "song-\($0.offset)", "Name": $0.element]
            }
            let json = try JSONSerialization.data(
                withJSONObject: ["Items": items, "TotalRecordCount": titles.count])
            return .json(try #require(String(bytes: json, encoding: .utf8)))
        }
    }

    @Test func aLettersPlaceIsFoundByLookingAtAFewTitles() async throws {
        let titles =
            (0..<300).map { "\(1000 + $0) Miles" }
            + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".flatMap { letter in (0..<373).map { "\(letter)song \(1000 + $0)" } }
        let transport = titleListTransport(titles)
        let library = JellyfinLibrary(connection: try freshConnection(), transport: transport)

        #expect(try await library.songOffset(before: "M") == 300 + 12 * 373)
        // The first song says how long the list is, two rounds of single songs come close, and one page settles it.
        let requests = await transport.requests
        #expect(requests.count <= 19)
        for request in requests {
            #expect(request.operationID == "GetItems")
            #expect(try pagingRequestURL(request.request).path == "/Items")
            let query = try pagingQuery(request.request)
            #expect(query["userId"] == ["user-1"])
            #expect(query["sortBy"] == ["Name", "Album", "SortName"])
            #expect(query["sortOrder"] == ["Ascending"])
            #expect(query["includeItemTypes"] == ["Audio"])
            #expect(query["recursive"] == ["true"])
            #expect(query["enableTotalRecordCount"] == ["true"])
            // Nothing of a song but its title.
            #expect(query["enableUserData"] == ["false"])
            #expect(query["enableImages"] == ["false"])
            #expect(query["fields"] == nil)
        }

        // A scrub back to a letter already found asks nothing, and a neighbour little.
        #expect(try await library.songOffset(before: "M") == 300 + 12 * 373)
        #expect(await transport.requests.count == requests.count)
        #expect(try await library.songOffset(before: "N") == 300 + 13 * 373)
        #expect(await transport.requests.count <= requests.count + 10)

        #expect(try await library.songOffset(before: "A") == 300)
        #expect(try await library.musicLibrarySongCount(before: "A", atOrAfter: nil) == 300)
        #expect(try await library.musicLibrarySongCount(before: nil, atOrAfter: "[") == 0)
        #expect(try await library.musicLibrarySongCount(before: "C", atOrAfter: "B") == 373)
        #expect(try await library.musicLibrarySongCount(before: nil, atOrAfter: nil) == titles.count)
    }

    @Test func aMissingLettersPlaceIsTheNextOnes() async throws {
        let transport = titleListTransport(["Apple", "Banjo", "Delta", "Zephyr"])
        let library = JellyfinLibrary(connection: try freshConnection(), transport: transport)
        #expect(try await library.songOffset(before: "C") == 2)
        #expect(try await library.songOffset(before: "A") == 0)
        #expect(try await library.songOffset(before: "Z") == 3)
        // One look at the list's length, then the whole of so short a list.
        #expect(await transport.requests.count == 2)
    }

    @Test(arguments: [#"{}"#, #"{"TotalRecordCount":-1}"#])
    func songOffsetRejectsMissingOrNegativeCounts(json: String) async throws {
        let transport = LibraryPagingTransport { _, _ in .json(json) }
        await #expect(throws: (any Error).self) {
            _ = try await JellyfinLibrary(connection: try freshConnection(), transport: transport).songOffset(
                before: "M")
        }
        #expect(await transport.requests.count == 1)
    }

    @Test func songOffsetPropagatesARejectedCountRequest() async throws {
        let transport = LibraryPagingTransport { _, _ in .init(status: .forbidden, json: #"{}"#) }
        await #expect(throws: (any Error).self) {
            _ = try await JellyfinLibrary(connection: try freshConnection(), transport: transport).songOffset(
                before: "M")
        }
        #expect(await transport.requests.count == 1)
    }

    @Test(arguments: [400, 404, 422, 501])
    func unsupportedSongOffsetCanUseSequentialPaging(status: Int) async throws {
        let transport = LibraryPagingTransport { _, _ in .init(status: .init(code: status), json: #"{}"#) }
        await #expect(throws: SongOffsetError.unavailable) {
            _ = try await JellyfinLibrary(connection: try freshConnection(), transport: transport).songOffset(
                before: "Z")
        }
        #expect(await transport.requests.count == 1)
    }

    @Test(arguments: ["", "a", "AA", "1", "É"])
    func songOffsetRejectsInvalidLettersWithoutRequests(letter: String) async throws {
        let transport = LibraryPagingTransport { _, _ in .json(#"{}"#) }
        await #expect(throws: (any Error).self) {
            _ = try await JellyfinLibrary(connection: connection(), transport: transport).songOffset(before: letter)
        }
        #expect(await transport.requests.isEmpty)
    }
    @Test func artistSongsRequestOneOrderedPageAndMapSongMetadata() async throws {
        let transport = LibraryPagingTransport { _, _ in
            .json(
                #"{"Items":[{"Id":"song-21","Name":"Northbound","Artists":["Juno Reyes","Ada Mirren"],"ArtistItems":[{"Id":"artist-1"}],"Album":"Roads","AlbumId":"album-1","ParentIndexNumber":2,"IndexNumber":3,"RunTimeTicks":2052500000,"NormalizationGain":-3.25,"UserData":{"PlayCount":14,"IsFavorite":true},"MediaSources":[{"Container":"flac","Bitrate":2304000}]},{"Id":"song-22","Name":"Southbound"}],"TotalRecordCount":98}"#
            )
        }
        let page = try await JellyfinLibrary(connection: connection(), transport: transport)
            .artistSongs(id: "artist-1", startIndex: 20, limit: 40)
        #expect(page.total == 98)
        #expect(page.songs.map(\.id) == ["song-21", "song-22"])
        let song = try #require(page.songs.first)
        #expect(song.track.title == "Northbound")
        #expect(song.track.artist == "Juno Reyes & Ada Mirren")
        #expect(song.track.artistId == "artist-1")
        #expect(song.track.albumId == "album-1")
        #expect(song.track.discNumber == 2)
        #expect(song.track.trackNumber == 3)
        #expect(song.track.duration == 205.25)
        #expect(song.track.container == "flac")
        #expect(song.track.bitrate == 2_304_000)
        #expect(song.track.trackGain == -3.25)
        #expect(song.playCount == 14)
        #expect(song.isFavorite)
        #expect(song.featuring == ["Ada Mirren"])
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.operationID == "GetItems")
        let query = try pagingQuery(request.request)
        #expect(query["userId"] == ["user-1"])
        #expect(query["artistIds"] == ["artist-1"])
        #expect(query["albumArtistIds"] == nil)
        #expect(query["includeItemTypes"] == ["Audio"])
        #expect(query["recursive"] == ["true"])
        #expect(query["startIndex"] == ["20"])
        #expect(query["limit"] == ["40"])
        #expect(query["sortBy"] == ["Album", "ParentIndexNumber", "IndexNumber"])
        #expect(query["sortOrder"] == ["Ascending"])
        #expect(query["fields"] == ["MediaSources"])
        #expect(query["enableUserData"] == ["true"])
        #expect(query["enableTotalRecordCount"] == ["true"])
    }

    @Test func artistSongPagesWithoutTotalsKeepAFullPageOpenAndFinishAShortPage() async throws {
        let transport = LibraryPagingTransport { request, _ in
            .json(
                try pagingQuery(request)["startIndex"] == ["20"]
                    ? #"{"Items":[{"Id":"first"},{"Id":"second"}]}"#
                    : #"{"Items":[{"Id":"last"}]}"#)
        }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let first = try await library.artistSongs(id: "artist-1", startIndex: 20, limit: 2)
        #expect(first.total == 23)
        let last = try await library.artistSongs(id: "artist-1", startIndex: 22, limit: 2)
        #expect(last.songs.map(\.id) == ["last"])
        #expect(last.total == 23)
        let requests = await transport.requests
        #expect(try requests.map { try pagingQuery($0.request)["startIndex"] } == [["20"], ["22"]])
    }

    @Test func savedPagesMapMixedFavoritesAndAdvanceByRawRecords() async throws {
        let transport = LibraryPagingTransport { request, _ in
            if try pagingQuery(request)["startIndex"] == ["10"] {
                return .json(
                    #"{"Items":[{"Id":"song-1","Type":"Audio","Name":"Song","UserData":{"IsFavorite":true}},{"Id":"album-1","Type":"MusicAlbum","Name":"Album","AlbumArtist":"Artist","ProductionYear":2025},{"Id":"artist-1","Type":"MusicArtist","Name":"Artist","AlbumCount":3,"SongCount":20},{"Id":"playlist-1","Type":"Playlist","Name":"Mix","SongCount":7,"CumulativeRunTimeTicks":2152500000,"DateCreated":"2026-10-01T12:00:00Z"},{"Id":"movie-1","Type":"Movie"},{"Id":"untyped"}],"TotalRecordCount":17}"#
                )
            }
            return .json(#"{"Items":[{"Id":"song-2","Type":"Audio","Name":"Last"}],"TotalRecordCount":17}"#)
        }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let first = try await library.savedItemsPage(startIndex: 10, limit: 6)
        #expect(first.items.map(\.id) == ["song-song-1", "album-album-1", "artist-artist-1", "playlist-playlist-1"])
        #expect(first.total == 17)
        #expect(first.nextStartIndex == 16)
        try #require(first.items.count == 4)
        guard case .song(let song) = first.items[0], case .album(let album) = first.items[1],
            case .artist(let artist) = first.items[2], case .playlist(let playlist) = first.items[3]
        else {
            Issue.record("Expected song, album, artist, and playlist hits in server order")
            return
        }
        #expect(song.isFavorite)
        #expect(album.title == "Album")
        #expect(album.artist == "Artist")
        #expect(album.year == 2025)
        #expect(artist.albumCount == 3)
        #expect(artist.songCount == 20)
        #expect(playlist.name == "Mix")
        #expect(playlist.songCount == 7)
        #expect(playlist.duration == 215.25)
        #expect(playlist.dateCreated != nil)
        let last = try await library.savedItemsPage(startIndex: first.nextStartIndex, limit: 6)
        #expect(last.items.map(\.id) == ["song-song-2"])
        #expect(last.nextStartIndex == 17)
        #expect(last.total == 17)
        let requests = await transport.requests
        #expect(requests.count == 2)
        for (index, request) in requests.enumerated() {
            #expect(request.operationID == "GetItems")
            #expect(try pagingRequestURL(request.request).path == "/Items")
            let query = try pagingQuery(request.request)
            #expect(query["userId"] == ["user-1"])
            #expect(query["isFavorite"] == ["true"])
            #expect(query["recursive"] == ["true"])
            #expect(query["includeItemTypes"] == ["Audio", "MusicAlbum", "MusicArtist", "Playlist"])
            #expect(query["sortBy"] == ["DateCreated"])
            #expect(query["sortOrder"] == ["Descending"])
            #expect(query["startIndex"] == [index == 0 ? "10" : "16"])
            #expect(query["limit"] == ["6"])
            #expect(
                query["fields"] == [
                    "MediaSources", "ChildCount", "CumulativeRunTimeTicks", "DateCreated", "ItemCounts",
                ])
            #expect(query["enableUserData"] == ["true"])
            #expect(query["enableTotalRecordCount"] == ["true"])
        }
    }

    @Test func savedPageWithoutTotalUsesRawCountForContinuation() async throws {
        let transport = LibraryPagingTransport { request, _ in
            .json(
                try pagingQuery(request)["startIndex"] == ["0"]
                    ? #"{"Items":[{"Id":"movie","Type":"Movie"},{"Id":"unknown"}]}"#
                    : #"{"Items":[]}"#)
        }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let first = try await library.savedItemsPage(startIndex: 0, limit: 2)
        #expect(first.items.isEmpty)
        #expect(first.nextStartIndex == 2)
        #expect(first.total == 3)
        let last = try await library.savedItemsPage(startIndex: first.nextStartIndex, limit: 2)
        #expect(last.items.isEmpty)
        #expect(last.nextStartIndex == 2)
        #expect(last.total == 2)
        #expect(await transport.requests.count == 2)
    }

    @Test func boundedPlaylistLoadsMetadataAndOnlyItsFirstPageBeforeFollowingTheOffset() async throws {
        let transport = LibraryPagingTransport { request, operationID in
            if operationID == "GetItem" {
                return .json(#"{"Id":"playlist-1","Name":"Mix","ChildCount":401,"CanDelete":true}"#)
            }
            let start = try pagingQuery(request)["startIndex"] == ["0"] ? 0 : 200
            return .json(pagingEntryFixture(start: start, count: 200, total: 401))
        }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let detail = try await library.playlist(id: "playlist-1", entryLimit: 200)
        #expect(detail.summary.name == "Mix")
        #expect(detail.summary.songCount == 401)
        #expect(detail.canEdit)
        #expect(detail.entries.count == 200)
        #expect(detail.entries.first?.id == "entry-0")
        #expect(detail.entries.last?.id == "entry-199")
        #expect(Set(detail.entries.map(\.song.id)) == ["song-shared"])
        let firstRequests = await transport.requests
        // Metadata, the listener's rights and the page.
        #expect(firstRequests.count == 3)
        #expect(firstRequests.filter { $0.operationID == "GetPlaylistItems" }.count == 1)
        #expect(firstRequests.filter { $0.operationID == "GetItem" }.count == 1)
        let metadata = try #require(firstRequests.first { $0.operationID == "GetItem" })
        #expect(try pagingRequestURL(metadata.request).path == "/Items/playlist-1")
        #expect(try pagingQuery(metadata.request)["userId"] == ["user-1"])
        let firstPage = try #require(firstRequests.first { $0.operationID == "GetPlaylistItems" })
        try expectEntryPageRequest(firstPage, startIndex: 0, limit: 200)

        let next = try await library.playlistEntries(id: "playlist-1", startIndex: 200, limit: 200)
        #expect(next.entries.count == 200)
        #expect(next.entries.first?.id == "entry-200")
        #expect(next.entries.last?.id == "entry-399")
        #expect(next.total == 401)
        #expect(Set(next.entries.map(\.song.id)) == ["song-shared"])
        #expect(Set((detail.entries + next.entries).map(\.id)).count == 400)
        let allRequests = await transport.requests
        #expect(allRequests.count == 4)
        let nextPage = try #require(allRequests.last)
        try expectEntryPageRequest(nextPage, startIndex: 200, limit: 200)
    }

    @Test func playlistEntryPagesWithoutTotalsPreserveDuplicateOccurrencesAndContinuation() async throws {
        let transport = LibraryPagingTransport { request, _ in
            .json(
                try pagingQuery(request)["startIndex"] == ["0"]
                    ? pagingEntryFixture(start: 0, count: 2)
                    : pagingEntryFixture(start: 2, count: 1))
        }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let first = try await library.playlistEntries(id: "playlist-1", startIndex: 0, limit: 2)
        #expect(first.entries.map(\.id) == ["entry-0", "entry-1"])
        #expect(first.entries.map(\.song.id) == ["song-shared", "song-shared"])
        #expect(first.total == 3)
        let last = try await library.playlistEntries(id: "playlist-1", startIndex: 2, limit: 2)
        #expect(last.entries.map(\.id) == ["entry-2"])
        #expect(last.total == 3)
        let requests = await transport.requests
        #expect(requests.count == 2)
        for (index, request) in requests.enumerated() {
            try expectEntryPageRequest(request, startIndex: index * 2, limit: 2)
        }
    }

    @Test(arguments: [#"{"Items":[{"Id":"song-1"}]}"#, #"{"Items":[{"Id":"song-1","PlaylistItemId":""}]}"#])
    func playlistEntryPagesRejectMissingOccurrenceIdentity(json: String) async throws {
        let transport = LibraryPagingTransport { _, _ in .json(json) }
        await #expect(throws: (any Error).self) {
            _ = try await JellyfinLibrary(connection: connection(), transport: transport)
                .playlistEntries(id: "playlist-1", startIndex: 0, limit: 200)
        }
    }

    @Test func playlistMembershipStopsAsSoonAsAllWantedSongsAreFound() async throws {
        let transport = LibraryPagingTransport { _, _ in
            .json(#"{"Items":[{"Id":"song-a"},{"Id":"song-a"},{"Id":"song-b"}],"TotalRecordCount":1000}"#)
        }
        let found = try await JellyfinLibrary(connection: connection(), transport: transport)
            .playlistMembership(of: ["song-a", "song-a", "song-b"], inPlaylist: "playlist-1")
        #expect(found == ["song-a", "song-b"])
        let requests = await transport.requests
        #expect(requests.count == 1)
        try expectMembershipRequest(try #require(requests.first), startIndex: 0)
    }

    @Test func playlistMembershipScansMissingSongsUsingEachRawPageCount() async throws {
        let transport = LibraryPagingTransport { request, _ in
            switch try pagingQuery(request)["startIndex"]?.first {
            case "0": return .json(#"{"Items":[{"Id":"song-a"},{}],"TotalRecordCount":5}"#)
            case "2": return .json(#"{"Items":[{"Id":"other"},{"Id":"song-b"}],"TotalRecordCount":5}"#)
            default: return .json(#"{"Items":[{"Id":"last"}],"TotalRecordCount":5}"#)
            }
        }
        let found = try await JellyfinLibrary(connection: connection(), transport: transport)
            .playlistMembership(of: ["song-a", "song-b", "missing"], inPlaylist: "playlist-1")
        #expect(found == ["song-a", "song-b"])
        let requests = await transport.requests
        #expect(requests.count == 3)
        for (index, request) in requests.enumerated() {
            try expectMembershipRequest(request, startIndex: index * 2)
        }
    }

    @Test func playlistMembershipContinuesAFullPageWithoutATotal() async throws {
        let transport = LibraryPagingTransport { request, _ in
            .json(
                try pagingQuery(request)["startIndex"] == ["0"]
                    ? pagingEntryFixture(start: 0, count: 200)
                    : #"{"Items":[{"Id":"song-last"}]}"#)
        }
        let found = try await JellyfinLibrary(connection: connection(), transport: transport)
            .playlistMembership(of: ["song-shared", "song-last", "missing"], inPlaylist: "playlist-1")
        #expect(found == ["song-shared", "song-last"])
        let requests = await transport.requests
        #expect(requests.count == 2)
        for (index, request) in requests.enumerated() {
            try expectMembershipRequest(request, startIndex: index * 200)
        }
    }

    @Test func emptyPlaylistMembershipDoesNotRequestMetadataOrEntries() async throws {
        let transport = LibraryPagingTransport { _, _ in .json(#"{}"#) }
        let found = try await JellyfinLibrary(connection: connection(), transport: transport)
            .playlistMembership(of: [], inPlaylist: "playlist-1")
        #expect(found.isEmpty)
        #expect(await transport.requests.isEmpty)
    }

    @Test func invalidPageInputsAreRejectedBeforeRequestingPages() async throws {
        let transport = LibraryPagingTransport { _, _ in .json(#"{}"#) }
        let library = JellyfinLibrary(connection: connection(), transport: transport)
        let outsideInt32 = Int(Int32.max) + 1
        for (start, limit) in [(-1, 1), (0, 0), (0, -1), (outsideInt32, 1), (0, outsideInt32)] {
            await #expect(throws: (any Error).self) {
                _ = try await library.artistSongs(id: "artist-1", startIndex: start, limit: limit)
            }
            await #expect(throws: (any Error).self) {
                _ = try await library.savedItemsPage(startIndex: start, limit: limit)
            }
            await #expect(throws: (any Error).self) {
                _ = try await library.playlistEntries(id: "playlist-1", startIndex: start, limit: limit)
            }
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test(arguments: [0, -1, Int(Int32.max) + 1])
    func boundedPlaylistRejectsInvalidEntryLimits(limit: Int) async throws {
        let transport = LibraryPagingTransport { _, _ in .json(#"{"Id":"playlist-1"}"#) }
        await #expect(throws: (any Error).self) {
            _ = try await JellyfinLibrary(connection: connection(), transport: transport)
                .playlist(id: "playlist-1", entryLimit: limit)
        }
        let requests = await transport.requests
        #expect(requests.allSatisfy { $0.operationID == "GetItem" })
    }

    private func expectEntryPageRequest(
        _ recorded: LibraryPagingTransport.RecordedRequest, startIndex: Int, limit: Int
    ) throws {
        #expect(recorded.operationID == "GetPlaylistItems")
        #expect(try pagingRequestURL(recorded.request).path == "/Playlists/playlist-1/Items")
        let query = try pagingQuery(recorded.request)
        #expect(query["userId"] == ["user-1"])
        #expect(query["startIndex"] == [String(startIndex)])
        #expect(query["limit"] == [String(limit)])
        #expect(query["fields"] == ["MediaSources"])
        #expect(query["enableUserData"] == ["true"])
    }

    private func expectMembershipRequest(_ recorded: LibraryPagingTransport.RecordedRequest, startIndex: Int) throws {
        #expect(recorded.operationID == "GetPlaylistItems")
        #expect(recorded.request.method == .get)
        #expect(try pagingRequestURL(recorded.request).path == "/Playlists/playlist-1/Items")
        let query = try pagingQuery(recorded.request)
        #expect(query["userId"] == ["user-1"])
        #expect(query["startIndex"] == [String(startIndex)])
        #expect(query["limit"] == ["200"])
        #expect(query["enableImages"] == ["false"])
        #expect(query["enableUserData"] == ["false"])
        #expect(query["fields"] == nil)
    }
}

private func pagingRequestURL(_ request: HTTPRequest) throws -> URL {
    let path = try #require(request.path)
    return try #require(URL(string: "https://music.example" + path))
}

private func pagingQuery(_ request: HTTPRequest) throws -> [String: [String]] {
    var values: [String: [String]] = [:]
    for item in URLComponents(url: try pagingRequestURL(request), resolvingAgainstBaseURL: false)?.queryItems ?? [] {
        values[item.name, default: []].append(item.value ?? "")
    }
    return values
}

private func pagingEntryFixture(start: Int, count: Int, total: Int? = nil) -> String {
    let items = (start..<(start + count)).map {
        #"{"Id":"song-shared","PlaylistItemId":"entry-\#($0)","Name":"Song"}"#
    }.joined(separator: ",")
    let totalField = total.map { ",\"TotalRecordCount\":\($0)" } ?? ""
    return "{\"Items\":[\(items)]\(totalField)}"
}

private actor LibraryPagingTransport: ClientTransport {
    struct RecordedRequest: Sendable {
        let request: HTTPRequest
        let operationID: String
    }

    struct Reply: Sendable {
        let status: HTTPResponse.Status
        let json: String

        static func json(_ json: String) -> Self { .init(status: .ok, json: json) }
    }

    private(set) var requests: [RecordedRequest] = []
    private let reply: @Sendable (HTTPRequest, String) throws -> Reply

    init(reply: @escaping @Sendable (HTTPRequest, String) throws -> Reply) {
        self.reply = reply
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        requests.append(RecordedRequest(request: request, operationID: operationID))
        let reply = try reply(request, operationID)
        var response = HTTPResponse(status: reply.status)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(reply.json.utf8)))
    }
}
