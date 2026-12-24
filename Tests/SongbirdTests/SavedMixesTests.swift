import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels
import Testing

@MainActor
@Suite(.patientLimit)
struct SavedMixesTests {
    /// A mix is renewed under the same id. The copy kept last is the one every reader gets.
    @Test func theCopyKeptLastReplacesBothCopies() async throws {
        let (store, accountID, forget) = try mixStore()
        defer { forget() }
        await SavedMixes.keep(mix(songs: ["old"]), accountID: accountID, store: store)
        await SavedMixes.keep(mix(songs: ["new"]), accountID: accountID, store: store)

        #expect(await SavedMixes.cached("daily", accountID: accountID)?.tracks.map(\.id) == ["new"])
        // iOS emptied Caches: the saved copy is as new.
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)
        #expect(await SavedMixes.cached("daily", accountID: accountID) == nil)
        #expect(await SavedMixes.mix("daily", accountID: accountID, store: store)?.tracks.map(\.id) == ["new"])
    }

    @Test func aMixWithoutSongsIsNotKept() async throws {
        let (store, accountID, forget) = try mixStore()
        defer { forget() }
        await SavedMixes.keep(mix(songs: ["song"]), accountID: accountID, store: store)
        await SavedMixes.keep(mix(songs: []), accountID: accountID, store: store)
        #expect(await SavedMixes.mix("daily", accountID: accountID, store: store)?.tracks.map(\.id) == ["song"])

        // One an earlier version kept empty counts as not kept.
        await ScreenResponseCache.save(mix(songs: []), accountID: accountID, key: SavedMixes.key("daily"))
        #expect(await SavedMixes.cached("daily", accountID: accountID) == nil)
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)
    }

    /// Only a mix that is listed without songs may be empty.
    @Test func aMixListedWithSongsThatComesWithoutAnyDidNotLoad() throws {
        func summary(songs: Int) -> AllstarrMix {
            AllstarrMix(
                id: "daily", kind: "daily", name: "Daily Mix", description: "Made for you", state: .ready,
                itemCount: songs, duration: 0, updatedAt: nil, coverURL: nil, inApps: true, playlistId: nil
            )
        }
        let song = PlayableTrack(id: "song", title: "Song", artist: "The Tidelines")
        #expect(throws: SavedMixes.SongsMissing.self) { try SavedMixes.songs([], of: summary(songs: 25)) }
        #expect(try SavedMixes.songs([], of: summary(songs: 0)).isEmpty)
        #expect(try SavedMixes.songs([song], of: summary(songs: 25)) == [song])
    }

    @Test func offlineAMixNeverSavedOpensInItsShape() async throws {
        let (store, accountID, forget) = try mixStore()
        defer { forget() }
        let cover = try #require(URL(string: "https://music.example/cover"))
        let summary = AllstarrMix(
            id: "daily", kind: "daily", name: "Daily Mix", description: "Made for you", state: .ready, itemCount: 30,
            duration: 5400, updatedAt: nil, coverURL: cover, inApps: true, playlistId: "playlist"
        )
        let shape = await SavedMixes.offline(summary, coverURLs: [cover], accountID: accountID, store: store)
        #expect(shape.title == "Daily Mix" && shape.tracks.isEmpty && shape.coverURLs == [cover])

        await SavedMixes.keep(mix(songs: ["song"]), accountID: accountID, store: store)
        let saved = await SavedMixes.offline(summary, coverURLs: [cover], accountID: accountID, store: store)
        #expect(saved.tracks.map(\.id) == ["song"])
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)
    }

    private func mix(songs: [String]) -> Mix {
        Mix(
            id: "daily", title: "Daily Mix", reason: "Made for you",
            tracks: songs.map { PlayableTrack(id: $0, title: $0, artist: "The Tidelines") }, coverURLs: []
        )
    }

    private func mixStore() throws -> (SavedPageStore, UUID, @MainActor () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "Saved Mixes \(UUID().uuidString)", directoryHint: .isDirectory)
        return (SavedPageStore(directory: directory), UUID(), { try? FileManager.default.removeItem(at: directory) })
    }
}
