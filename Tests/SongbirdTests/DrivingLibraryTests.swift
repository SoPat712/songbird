import Foundation
import ServerKit
import SongbirdModels
import Testing

@MainActor
@Suite(.patientLimit)
struct DrivingLibraryTests {
    private func request(_ accountID: UUID, readsMixes: Bool = false) -> DrivingLibrary.Request {
        DrivingLibrary.Request(
            source: LibrarySourceID(accountID: accountID, musicConnection: nil), isOffline: false,
            readsMixes: readsMixes)
    }

    private func song(_ id: String) -> LibraryTrack {
        LibraryTrack(track: PlayableTrack(id: id, title: "Song \(id)", artist: "Artist", duration: 180))
    }

    private func mix(_ id: String, songs: [String]) -> Mix {
        Mix(id: id, title: "Mix \(id)", reason: "", tracks: songs.map { song($0).track }, coverURLs: [])
    }

    /// The server can't be reached here: what was kept is all there is.
    @Test func thePagesOpenWithWhatTheyLastHeld() async throws {
        let accountID = UUID()
        await ScreenResponseCache.save([song("a"), song("b")], accountID: accountID, key: "driving.favorites")
        await ScreenResponseCache.save(
            [mix("one", songs: ["a"]), mix("empty", songs: [])], accountID: accountID, key: "home.mixes")
        let library = DrivingLibrary()
        await library.load(request(accountID), connection: nil, service: nil)

        #expect(library.favorites.items.map(\.id) == ["a", "b"])
        #expect(library.favorites.phase == .ready)
        // Home's list, without the mix that has nothing to play.
        #expect(library.mixes.items.map(\.id) == ["one"])
        // The next opening asks the server again.
        #expect(library.favorites.isOld)
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)
    }

    @Test func withNothingKeptItSaysThatItCouldNotLoad() async {
        let library = DrivingLibrary()
        #expect(library.favorites.phase == .reading)
        await library.load(request(UUID()), connection: nil, service: nil)
        #expect(library.favorites.phase == .failed)
        #expect(library.mixes.phase == .failed)
    }

    /// The page that asked is closed before the answer.
    @Test func aReadOutlivesItsPage() async {
        let library = DrivingLibrary()
        await library.load(request(UUID()), connection: nil, service: nil)
        let reads = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return [library.refreshFavorites(nil), library.refreshMixes(nil, nil)]
        }.value
        for read in reads { await read.value }
        // Not loading dots for good: it says so, and the next opening asks again.
        #expect(library.favorites.phase == .failed)
        #expect(library.favorites.isOld)
        #expect(library.mixes.phase == .failed)
        #expect(library.mixes.isOld)
        // A read that is over makes room for the next one.
        #expect(library.refreshFavorites(nil) != reads[0])
    }

    @Test func anotherAccountStartsEmpty() async throws {
        let accountID = UUID()
        await ScreenResponseCache.save([song("a")], accountID: accountID, key: "driving.favorites")
        let library = DrivingLibrary()
        await library.load(request(accountID), connection: nil, service: nil)
        #expect(library.holds(request(accountID).source))

        let other = request(UUID())
        await library.load(other, connection: nil, service: nil)
        #expect(library.favorites.items.isEmpty)
        #expect(library.holds(other.source))
        #expect(!library.holds(request(accountID).source))
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)
    }

    @Test func theServersOwnMixesReplaceTheMadeOnes() async throws {
        let accountID = UUID()
        await ScreenResponseCache.save([song("a")], accountID: accountID, key: "driving.favorites")
        await ScreenResponseCache.save([mix("made", songs: ["a"])], accountID: accountID, key: "home.mixes")
        let library = DrivingLibrary()
        await library.load(request(accountID), connection: nil, service: nil)
        #expect(library.mixes.items.map(\.id) == ["made"])

        await library.load(request(accountID, readsMixes: true), connection: nil, service: nil)
        #expect(library.mixes.items.isEmpty)
        #expect(library.favorites.items.map(\.id) == ["a"])
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)
    }

    @Test func aSlowServerLeavesTheKeptSongsToPlay() async {
        struct Failure: Error {}
        let quick = await DrivingLibrary.first(of: { "new" }, orAfter: .seconds(30), "kept")
        #expect(quick == "new")
        let failed = await DrivingLibrary.first(of: { throw Failure() }, orAfter: .seconds(30), "kept")
        #expect(failed == "kept")
        let slow = await DrivingLibrary.first(
            of: {
                try await Task.sleep(for: .seconds(60))
                return "new"
            }, orAfter: .milliseconds(20), "kept")
        #expect(slow == "kept")
    }

    @Test func shufflingAllTheMixesTakesEverySongOnce() async {
        let mixes = [mix("one", songs: ["a", "b"]), mix("two", songs: ["b", "c"])].map(DrivingMix.made)
        let songs = await DrivingLibrary.allSongs(of: mixes, accountID: nil, service: nil)
        #expect(songs.map(\.id) == ["a", "b", "c"])
        #expect(await DrivingLibrary.allSongs(of: [], accountID: nil, service: nil, patience: .zero).isEmpty)
    }
}
