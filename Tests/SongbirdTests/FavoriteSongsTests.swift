import Foundation
import ServerKit
import SongbirdModels
import Testing

@MainActor
struct FavoriteSongsTests {
    /// Offline a pin and the car said there were no favorites once iOS had emptied Caches, while the page had them all.
    @Test func theSavedFavoritesOutliveTheCopyInCaches() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "Favorite Songs \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedPageStore(directory: directory)
        let accountID = UUID()
        await ScreenResponseCache.savePage(
            [favorite("top")], total: 2, nextStartIndex: 1, accountID: accountID, key: "saved-songs")

        // Before anything is saved for good, the copy in Caches is all there is.
        let cached = await FavoriteSongs.saved(accountID: accountID, libraries: ["family"], store: store)
        #expect(cached.map(\.id) == ["top"])

        await SavedPages.saveList(
            [favorite("top"), favorite("further down")], total: 2, accountID: accountID,
            key: SavedPages.key("saved-songs", libraries: ["family"]), store: store)
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)
        let saved = await FavoriteSongs.saved(accountID: accountID, libraries: ["family"], store: store)
        #expect(Set(saved.map(\.id)) == ["top", "further down"])
        // Another choice of music libraries has other favorites.
        #expect(await FavoriteSongs.saved(accountID: accountID, libraries: ["children"], store: store).isEmpty)
    }

    private func favorite(_ id: String) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: id, artist: "The Tidelines"), isFavorite: true))
    }
}
