import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels
import Testing

@testable import ServerKit

private let songA = String(repeating: "a", count: 32)
private let songB = String(repeating: "b", count: 32)

/// Jellyfin from 10.10 gives every copy of a song in a playlist the same entry id, the song's own.
struct PlaylistCopiesTests {
    @Test func everyCopyOfASongIsAnEntryOfItsOwnAcrossPages() async throws {
        let server = CopiesServer(songs: [songA, songB, songA, songA])
        let library = server.library()
        let first = try await library.playlistEntryPage(id: "playlist", startIndex: 0, limit: 3)
        #expect(first.entries.map(\.id) == [songA, songB, "\(songA)#2"])
        let last = try await library.playlistEntryPage(id: "playlist", startIndex: 3, limit: 3)

        var all = PlaylistEntryCollection(entries: first.entries, dateAddedByEntryID: first.dateAddedByEntryID)
        all.append(contentsOf: last.entries, dateAddedByEntryID: last.dateAddedByEntryID)
        #expect(all.entries.map(\.id) == [songA, songB, "\(songA)#2", "\(songA)#3"])
        #expect(all.entries.map(\.song.id) == [songA, songB, songA, songA])
        #expect(all.dateAddedByEntryID.count == 4)
        // Collected again, as from the copy kept on the phone, they stay what they are.
        #expect(PlaylistEntryCollection(entries: all.entries).entries == all.entries)
        #expect(try await library.playlist(id: "playlist").entries.map(\.id) == all.entries.map(\.id))
    }

    /// What the queue and the car read behind a playlist's first page: a later copy is known by its place, not dropped.
    @Test func aPageOnItsOwnSaysWhichEntriesMayComeAgain() async throws {
        let library = CopiesServer(songs: [songA, songB, songA]).library()
        let first = try await library.playlistEntries(id: "playlist", startIndex: 0, limit: 2).entries
        let last = try await library.playlistEntries(id: "playlist", startIndex: 2, limit: 2).entries
        #expect(last.map(\.id) == [songA])
        #expect(last.allSatisfy { !$0.idNamesOneCopy })
        #expect((first + last).numberingCopies().map(\.id) == [songA, songB, "\(songA)#2"])
        // Joined page by page, the copies counted before keep their numbers.
        #expect((first.numberingCopies() + last).numberingCopies().map(\.id) == [songA, songB, "\(songA)#2"])
        let named = PlaylistDetail.Entry(id: "entry-7", song: first[0].song)
        #expect(named.idNamesOneCopy)
    }

    @Test func removingSomeCopiesRemovesNothingAndSaysWhy() async throws {
        let server = CopiesServer(songs: [songA, songB, songA])
        let library = server.library()
        await #expect(throws: PlaylistEditError.otherCopiesWouldGo) {
            try await library.remove(entryIds: ["\(songA)#2"], fromPlaylist: "playlist")
        }
        #expect(await server.removed.isEmpty)

        try await library.remove(entryIds: [songB], fromPlaylist: "playlist")
        try await library.remove(entryIds: [songA, "\(songA)#2"], fromPlaylist: "playlist")
        #expect(await server.removed == [[songB], [songA]])
    }

    @Test func aLaterCopyIsNotMovedInPlaceOfTheFirst() async throws {
        let library = CopiesServer(songs: [songA, songB, songA]).library()
        await #expect(throws: PlaylistEditError.copyCannotMove) {
            try await library.move(entryId: "\(songA)#2", inPlaylist: "playlist", to: 0)
        }
    }

    @Test func longListsAreSentAHundredAtATime() async throws {
        let server = CopiesServer(songs: [])
        let library = server.library()
        let ids = (0..<250).map { "song-\($0)" }
        try await library.add(ids, toPlaylist: "playlist")
        try await library.remove(entryIds: ids, fromPlaylist: "playlist")
        #expect(await server.added.map(\.count) == [100, 100, 50])
        #expect(await server.added.flatMap(\.self) == ids)
        #expect(await server.removed.map(\.count) == [100, 100, 50])
    }

    /// `CanDelete` is true for any administrator and false for everyone a playlist is shared with.
    @Test(arguments: [
        (true, #"{"UserId":"listener","CanEdit":true}"#, 200, true),
        (false, #"{"UserId":"listener","CanEdit":true}"#, 200, true),
        (false, #"{"UserId":"listener","CanEdit":false}"#, 200, false),
        (true, #""User permissions not found""#, 404, false), (true, "", 403, false),
        // The server couldn't say, so CanDelete stands in.
        (true, "", 500, true), (false, "", 500, false),
    ])
    func editingFollowsTheListenersRights(canDelete: Bool, rights: String, status: Int, canEdit: Bool) async throws {
        let library = CopiesServer(songs: [songA], canDelete: canDelete, rights: (status, rights)).library()
        #expect(try await library.playlistPresentation(id: "playlist").detail.canEdit == canEdit)
        #expect(try await library.playlist(id: "playlist").canEdit == canEdit)
    }

    @Test(
        arguments: [(true, 200, ["playlist"]), (false, 200, []), (false, 500, ["playlist"])] as [(Bool, Int, [String])])
    func addToPlaylistLeavesOutPlaylistsTheListenerMayOnlyPlay(
        canEdit: Bool, status: Int, offered: [String]
    ) async throws {
        let library = CopiesServer(songs: [], canDelete: false, rights: (status, #"{"CanEdit":\#(canEdit)}"#)).library()
        #expect(try await library.playlistsForAdding().map(\.id) == offered)
    }

    /// A later Jellyfin may drop the retired list of music genres.
    @Test func genresComeFromTheMusicLibrariesWhenTheirOwnRouteIsGone() async throws {
        let server = CopiesServer(songs: [])
        #expect(try await server.library().musicGenres(matching: "jazz") == ["Jazz"])
        #expect(await server.genreParents == ["music"])
    }
}

private actor CopiesServer: ClientTransport {
    private let songs: [String]
    private let canDelete: Bool
    private let rights: (status: Int, body: String)
    private(set) var added: [[String]] = []
    private(set) var removed: [[String]] = []
    private(set) var genreParents: [String] = []

    init(
        songs: [String], canDelete: Bool = true, rights: (Int, String) = (200, #"{"UserId":"listener","CanEdit":true}"#)
    ) {
        self.songs = songs
        self.canDelete = canDelete
        self.rights = rights
    }

    nonisolated func library() -> JellyfinLibrary {
        JellyfinLibrary(
            connection: JellyfinConnection(
                baseURL: URL(string: "https://music.example")!, authorization: "test-token", deviceId: "device",
                userId: "listener", isAllstarr: false),
            transport: self, reads: JellyfinReadCache())
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let items = URLComponents(string: request.path ?? "")?.queryItems ?? []
        func values(_ name: String) -> [String] {
            items.filter { $0.name == name }.flatMap { ($0.value ?? "").split(separator: ",").map(String.init) }
        }
        let playlist = #"{"Id":"playlist","Name":"Roads","Type":"Playlist","CanDelete":\#(canDelete)}"#
        switch operationID {
        case "GetItem": return reply(200, playlist)
        case "GetItems": return reply(200, #"{"Items":[\#(playlist)],"TotalRecordCount":1}"#)
        case "GetPlaylist":
            return reply(200, #"{"ItemIds":[\#(songs.map { "\"\($0)\"" }.joined(separator: ","))]}"#)
        case "GetPlaylistUser": return reply(rights.status, rights.body)
        case "GetPlaylistItems":
            let start = values("startIndex").first.flatMap(Int.init) ?? 0
            let limit = values("limit").first.flatMap(Int.init) ?? songs.count
            let rows = songs.dropFirst(start).prefix(limit).map {
                #"{"Id":"\#($0)","PlaylistItemId":"\#($0)","Name":"Song","DateCreated":"2026-10-01T12:00:00Z"}"#
            }
            return reply(200, #"{"Items":[\#(rows.joined(separator: ","))],"TotalRecordCount":\#(songs.count)}"#)
        case "AddItemToPlaylist":
            added.append(values("ids"))
            return (HTTPResponse(status: .noContent), nil)
        case "RemoveItemFromPlaylist":
            removed.append(values("entryIds"))
            return (HTTPResponse(status: .noContent), nil)
        case "GetUserViews":
            return reply(
                200, #"{"Items":[{"Id":"music","Name":"Music","CollectionType":"music"}],"TotalRecordCount":1}"#)
        case "GetGenres":
            genreParents += values("parentId")
            return reply(200, #"{"Items":[{"Id":"genre","Name":"Jazz"}],"TotalRecordCount":1}"#)
        default: return reply(404, "")
        }
    }

    private func reply(_ status: Int, _ body: String) -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: .init(code: status))
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(body.utf8)))
    }
}
