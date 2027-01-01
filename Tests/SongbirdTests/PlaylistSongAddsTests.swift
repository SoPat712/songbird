import Foundation
import SongbirdModels
import Testing

@MainActor
struct PlaylistSongAddsTests {
    private let server = ListServer()

    private func adds() -> PlaylistSongAdds {
        let server = server
        return PlaylistSongAdds(
            server: .init(
                add: { try await server.add($0.id) }, takeOut: { try await server.takeOut($0.id) },
                holds: { server.songs.contains($0.id) }))
    }

    private func song(_ id: String) -> LibraryTrack {
        LibraryTrack(track: PlayableTrack(id: id, title: id, artist: "Juno Reyes"))
    }

    /// The first request is the slowest: sent side by side, its song would end up last.
    @Test func quickTapsKeepTheirOrder() async {
        let adds = adds()
        let ids = (1...12).map { "song-\($0)" }
        server.delays = ["song-1": 40, "song-3": 15]
        for id in ids { adds.tap(song(id)) }
        #expect(ids.allSatisfy { adds.mark(for: $0) == .added })
        await adds.settle()
        #expect(server.songs == ids)
        #expect(server.mostAtOnce == 1)
        #expect(adds.confirmed == ids)
    }

    @Test func aSecondTapTakesTheSongOutAgain() async {
        let adds = adds()
        adds.tap(song("a"))
        adds.tap(song("b"))
        await adds.settle()
        adds.tap(song("a"))
        #expect(adds.mark(for: "a") == .canAdd)
        await adds.settle()
        #expect(server.songs == ["b"])
        #expect(adds.confirmed == ["b"])
    }

    /// Taken back before its turn came, nothing was asked of the server.
    @Test func takenBackInTimeItIsNeverSent() async {
        let adds = adds()
        adds.tap(song("a"))
        adds.tap(song("b"))
        adds.tap(song("b"))
        await adds.settle()
        #expect(server.log == ["add a"])
        #expect(adds.mark(for: "b") == .canAdd)
    }

    @Test func takenBackWhileItIsBeingAddedItGoesOutAfterwards() async {
        let adds = adds()
        server.held = ["a"]
        adds.tap(song("a"))
        await server.receives("add a")
        adds.tap(song("a"))
        server.held = []
        await adds.settle()
        #expect(server.log == ["add a", "remove a"])
        #expect(server.songs.isEmpty && adds.mark(for: "a") == .canAdd)
    }

    @Test func oneThatFailsLeavesTheOthersAndCanBeTriedAgain() async {
        let adds = adds()
        var ends: [Set<String>] = []
        adds.finished = { _, failed in ends.append(failed) }
        server.refused = ["b"]
        for id in ["a", "b", "c"] { adds.tap(song(id)) }
        await adds.settle()
        #expect(server.songs == ["a", "c"])
        #expect(adds.mark(for: "b") == .addFailed && adds.mark(for: "c") == .added)
        server.refused = []
        adds.tap(song("b"))
        #expect(adds.mark(for: "b") == .added)
        await adds.settle()
        #expect(server.songs == ["a", "c", "b"])
        #expect(ends == [["b"], []])
    }

    /// Taken back and wanted again while the first try was failing: the second one counts.
    @Test func tappedAgainDuringAFailureItIsSentAgain() async {
        let adds = adds()
        server.held = ["a"]
        server.refusals = ["a": 1]
        adds.tap(song("a"))
        await server.receives("add a")
        adds.tap(song("a"))
        adds.tap(song("a"))
        server.held = []
        await adds.settle()
        #expect(server.songs == ["a"] && adds.mark(for: "a") == .added)
    }

    /// The server added it and the answer was lost: trying again must not list it twice.
    @Test func aSongWhoseAnswerWasLostIsNotAddedTwice() async {
        let adds = adds()
        server.answersLost = ["a"]
        adds.tap(song("a"))
        await adds.settle()
        #expect(adds.mark(for: "a") == .addFailed)
        server.answersLost = []
        adds.tap(song("a"))
        await adds.settle()
        #expect(server.songs == ["a"])
        #expect(adds.mark(for: "a") == .added && adds.confirmed == ["a"])
    }

    @Test func aSongThatCouldNotBeTakenOutStaysMarkedAsIn() async {
        let adds = adds()
        adds.tap(song("a"))
        await adds.settle()
        server.refused = ["a"]
        adds.tap(song("a"))
        await adds.settle()
        #expect(adds.mark(for: "a") == .removeFailed)
        #expect(adds.mark(for: "a")?.isIn == true)
        #expect(server.songs == ["a"])
    }

    /// A tap still waiting would take out the listener's old copy.
    @Test func aSongThePlaylistHadIsNeitherAddedNorTakenOut() async {
        server.songs = ["a"]
        let server = server
        let adds = PlaylistSongAdds(
            server: .init(
                had: { song in
                    try await Task.sleep(for: .milliseconds(30))
                    return song.id == "a"
                }, add: { try await server.add($0.id) }, takeOut: { try await server.takeOut($0.id) },
                holds: { server.songs.contains($0.id) }))
        adds.tap(song("a"))
        try? await Task.sleep(for: .milliseconds(10))
        adds.tap(song("a"))
        adds.tap(song("b"))
        await adds.settle()
        #expect(server.log == ["add b"])
        #expect(adds.mark(for: "a") == nil && adds.mark(for: "b") == .added)
    }

    @Test func aSongTakenOutOnThePageCanBeAddedAgain() async {
        let adds = adds()
        adds.tap(song("a"))
        adds.tap(song("b"))
        await adds.settle()
        server.songs = ["b"]
        adds.forget(PlaylistSongSet([song("a").track]))
        #expect(adds.mark(for: "a") == nil && adds.mark(for: "b") == .added)
        adds.tap(song("a"))
        await adds.settle()
        #expect(server.songs == ["b", "a"])
    }

    /// Only the end of a long playlist is read, and of two copies the newer one goes.
    @Test func theNewestCopyIsFoundAtTheEndOfALongPlaylist() async throws {
        let entries = (0..<450).map {
            PlaylistDetail.Entry(id: "entry-\($0)", song: song($0 == 10 || $0 == 440 ? "a" : "s\($0)"))
        }
        var asked: [Int] = []
        let found = try await PlaylistAdditions.newestEntry(of: song("a").track, in: "list") { start, limit in
            asked.append(start)
            return (Array(entries.dropFirst(start).prefix(limit)), entries.count)
        }
        #expect(found?.id == "entry-440")
        #expect(asked == [0, 250])
    }

    /// Added by a service's id, a song is listed by the id the server gave its recording.
    @Test func aStreamedSongIsFoundUnderItsOtherID() async throws {
        let listed = PlayableTrack(
            id: "ext-allstarr-song-1", title: "Paper Boats", artist: "Juno Reyes", duration: 201)
        let tapped = PlayableTrack(
            id: "ext-example-song-9", title: "Paper boats", artist: "Juno Reyes", duration: 200.4)
        let found = try await PlaylistAdditions.newestEntry(of: tapped, in: "list") { _, _ in
            ([PlaylistDetail.Entry(id: "entry", song: LibraryTrack(track: listed))], 1)
        }
        #expect(found?.id == "entry")
    }
}

/// A playlist on a server that takes its time, refuses songs, or loses its answers.
@MainActor
private final class ListServer {
    var songs: [String] = []
    var log: [String] = []
    /// Milliseconds.
    var delays: [String: Int] = [:]
    /// Songs that get no answer yet.
    var held: Set<String> = []
    var refused: Set<String> = []
    /// How many times a song is refused before it is taken.
    var refusals: [String: Int] = [:]
    var answersLost: Set<String> = []
    private(set) var mostAtOnce = 0
    private var running = 0

    func add(_ id: String) async throws {
        try await answer("add \(id)", id: id) { songs.append(id) }
    }

    func takeOut(_ id: String) async throws {
        try await answer("remove \(id)", id: id) { songs.removeAll { $0 == id } }
    }

    func receives(_ request: String) async {
        while !log.contains(request) { await Task.yield() }
    }

    private func answer(_ request: String, id: String, change: () -> Void) async throws {
        running += 1
        defer { running -= 1 }
        mostAtOnce = max(mostAtOnce, running)
        log.append(request)
        if let delay = delays[id] { try await Task.sleep(for: .milliseconds(delay)) }
        while held.contains(id) { try await Task.sleep(for: .milliseconds(1)) }
        if let left = refusals[id], left > 0 {
            refusals[id] = left - 1
            throw URLError(.badServerResponse)
        }
        if refused.contains(id) { throw URLError(.badServerResponse) }
        change()
        if answersLost.contains(id) { throw URLError(.networkConnectionLost) }
    }
}
