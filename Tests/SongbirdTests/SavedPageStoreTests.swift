import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

struct SavedPageStoreTests {
    @Test func aSavedPageReadsBackAfterTheAppReopens() async throws {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountID = UUID()
        let expected = savedPageValue(revision: 1)
        let first = SavedPageStore(directory: directory)

        try await first.save(expected, accountID: accountID, key: "home.recent")
        #expect(await first.page(SavedPageSnapshot.self, accountID: accountID, key: "home.recent") == .saved(expected))
        let reopened = SavedPageStore(directory: directory)
        #expect(
            await reopened.page(SavedPageSnapshot.self, accountID: accountID, key: "home.recent") == .saved(expected))
        #expect(await reopened.page(SavedPageSnapshot.self, accountID: accountID, key: "home.recent").value == expected)
    }

    @Test func aLaterSaveReplacesThePage() async throws {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountID = UUID()
        let store = SavedPageStore(directory: directory)
        try await store.save(savedPageValue(revision: 1), accountID: accountID, key: "library")
        try await store.save(savedPageValue(revision: 2), accountID: accountID, key: "library")

        #expect(await store.page(SavedPageSnapshot.self, accountID: accountID, key: "library").value?.revision == 2)
    }

    @Test func accountsAndPagesAreKeptApart() async throws {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstID = UUID()
        let secondID = UUID()
        let store = SavedPageStore(directory: directory)
        try await store.save(savedPageValue(revision: 1), accountID: firstID, key: "home.recent")
        try await store.save(savedPageValue(revision: 2), accountID: secondID, key: "home.recent")
        try await store.save(savedPageValue(revision: 3), accountID: firstID, key: "albums:title")

        let reopened = SavedPageStore(directory: directory)
        #expect(
            await reopened.page(SavedPageSnapshot.self, accountID: firstID, key: "home.recent").value?.revision == 1)
        #expect(
            await reopened.page(SavedPageSnapshot.self, accountID: secondID, key: "home.recent").value?.revision == 2)
        #expect(
            await reopened.page(SavedPageSnapshot.self, accountID: firstID, key: "albums:title").value?.revision == 3)
        // The second account never saved its albums: it gets placeholders, not the first account's list.
        #expect(await reopened.page(SavedPageSnapshot.self, accountID: secondID, key: "albums:title") == .placeholder)
    }

    @Test func aPageThatWasNeverSavedIsThePlaceholderState() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedPageStore(directory: directory)

        let page = await store.page(SavedPageSnapshot.self, accountID: UUID(), key: "home.recent")
        #expect(page == .placeholder)
        #expect(page.value == nil)
        // Reading made nothing: there is no folder until a page saves.
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    @Test(arguments: ["{invalid-json", #"{"revision":"incompatible","titles":[]}"#])
    func anUnreadablePageIsThePlaceholderState(contents: String) async throws {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountID = UUID()
        let store = SavedPageStore(directory: directory)
        try await store.save(savedPageValue(revision: 1), accountID: accountID, key: "library")
        let folder = directory.appending(path: accountID.uuidString, directoryHint: .isDirectory)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let file = try #require(files.first { $0.pathExtension == "json" })
        try Data(contents.utf8).write(to: file, options: .atomic)

        let reopened = SavedPageStore(directory: directory)
        #expect(await reopened.page(SavedPageSnapshot.self, accountID: accountID, key: "library") == .placeholder)
    }

    @Test func aSignedOutAccountsPagesAreRemovedAndItsLateSaveIsDropped() async throws {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let removedID = UUID()
        let remainingID = UUID()
        let store = SavedPageStore(directory: directory)
        try await store.save(savedPageValue(revision: 1), accountID: removedID, key: "library")
        try await store.save(savedPageValue(revision: 2), accountID: remainingID, key: "library")

        try await store.retainAccounts([remainingID])
        try await store.save(savedPageValue(revision: 99), accountID: removedID, key: "library")

        #expect(await store.page(SavedPageSnapshot.self, accountID: removedID, key: "library") == .placeholder)
        #expect(await store.page(SavedPageSnapshot.self, accountID: remainingID, key: "library").value?.revision == 2)
        let folder = directory.appending(path: removedID.uuidString, directoryHint: .isDirectory)
        #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
    }

    /// Every artist opened leaves a page: past the limit the ones saved longest ago go, and no other page does.
    @Test func onlyTheArtistsSavedLastKeepTheirPages() async throws {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountID = UUID()
        let store = SavedPageStore(directory: directory)
        try await store.save(savedPageValue(revision: 1), accountID: accountID, key: "library")
        try await store.save(savedPageValue(revision: 2), accountID: accountID, key: "album:first")
        for index in 0..<(SavedPageStore.pagesPerKind + 2) {
            try await store.save(savedPageValue(revision: index), accountID: accountID, key: "artist:\(index)")
        }

        #expect(await store.page(SavedPageSnapshot.self, accountID: accountID, key: "artist:0") == .placeholder)
        #expect(await store.page(SavedPageSnapshot.self, accountID: accountID, key: "artist:1") == .placeholder)
        #expect(await store.page(SavedPageSnapshot.self, accountID: accountID, key: "artist:2").value?.revision == 2)
        #expect(await store.page(SavedPageSnapshot.self, accountID: accountID, key: "library").value?.revision == 1)
        #expect(await store.page(SavedPageSnapshot.self, accountID: accountID, key: "album:first").value?.revision == 2)
    }

    @Test func savedPagesAreLeftOutOfBackups() async throws {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedPageStore(directory: directory)
        try await store.save(savedPageValue(revision: 1), accountID: UUID(), key: "library")
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func lyricsOfARemovedDownloadGo() async throws {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountID = UUID()
        let store = SavedPageStore(directory: directory)
        try await store.save(savedPageValue(revision: 1), accountID: accountID, key: "lyrics:gone")
        try await store.save(savedPageValue(revision: 2), accountID: accountID, key: "lyrics:here")
        await DownloadedLyrics.forget(itemId: "gone", accountId: accountID, store: store)
        #expect(await store.page(SavedPageSnapshot.self, accountID: accountID, key: "lyrics:gone") == .placeholder)
        #expect(await store.page(SavedPageSnapshot.self, accountID: accountID, key: "lyrics:here").value?.revision == 2)
    }
}

@MainActor
struct SavedPagesTests {
    @Test func aListRoundTripsWithItsTotal() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedPageStore(directory: directory)
        let accountID = UUID()
        let albums = savedAlbums(0..<3)

        await SavedPages.saveList(albums, total: 3, accountID: accountID, key: "albums:title", store: store)
        let saved = await SavedPages.list(AlbumSummary.self, accountID: accountID, key: "albums:title", store: store)
            .value

        #expect(saved?.items == albums)
        #expect(saved?.total == 3)
    }

    @Test func aListThatWasNeverSavedIsThePlaceholderState() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedPageStore(directory: directory)

        let page = await SavedPages.list(AlbumSummary.self, accountID: UUID(), key: "albums:title", store: store)
        #expect(page.value == nil)
        // No account, nothing to read or save under.
        await SavedPages.saveList(savedAlbums(0..<2), total: 2, accountID: nil, key: "albums:title", store: store)
        #expect(
            await SavedPages.list(AlbumSummary.self, accountID: nil, key: "albums:title", store: store).value == nil)
    }

    @Test func aShorterLoadKeepsTheRowsSavedPastIt() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedPageStore(directory: directory)
        let accountID = UUID()
        // The list was once scrolled to its end.
        await SavedPages.saveList(
            savedAlbums(0..<6), total: 6, accountID: accountID, key: "albums:recentlyAdded", store: store)

        // The next visit loads only the first rows, with an album added since at the top.
        let fresh = savedAlbums(100..<101) + savedAlbums(0..<2)
        await SavedPages.saveList(fresh, total: 7, accountID: accountID, key: "albums:recentlyAdded", store: store)

        let saved = await SavedPages.list(
            AlbumSummary.self, accountID: accountID, key: "albums:recentlyAdded", store: store
        ).value
        #expect(
            saved?.items.map(\.id) == ["album-100", "album-0", "album-1", "album-2", "album-3", "album-4", "album-5"])
        #expect(saved?.total == 7)
    }

    @Test func aWholeListReplacesWhatWasSavedAndNeverOutgrowsTheServersCount() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedPageStore(directory: directory)
        let accountID = UUID()
        await SavedPages.saveList(savedAlbums(0..<6), total: 6, accountID: accountID, key: "artists:name", store: store)

        // Every row loaded: rows that are gone from the server are gone from the saved list.
        await SavedPages.saveList(savedAlbums(0..<3), total: 3, accountID: accountID, key: "artists:name", store: store)
        #expect(
            await SavedPages.list(AlbumSummary.self, accountID: accountID, key: "artists:name", store: store).value?
                .items.count == 3)

        // A first page of a list that shrank keeps no more rows than the list has.
        await SavedPages.saveList(savedAlbums(0..<6), total: 6, accountID: accountID, key: "albums:title", store: store)
        await SavedPages.saveList(savedAlbums(0..<2), total: 4, accountID: accountID, key: "albums:title", store: store)
        #expect(
            await SavedPages.list(AlbumSummary.self, accountID: accountID, key: "albums:title", store: store).value?
                .items.map(\.id)
                == ["album-0", "album-1", "album-2", "album-3"])
    }

    @Test func aHomeSectionRoundTripsThroughItsSnapshot() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedPageStore(directory: directory)
        let accountID = UUID()
        let played = Date(timeIntervalSince1970: 1_793_635_200)
        let recent = [
            RecentPlay(
                song: LibraryTrack(
                    track: PlayableTrack(
                        id: "song", title: "Two Moons Over Ohio", artist: "Juno Reyes", albumId: "album"),
                    playCount: 4, isFavorite: true
                ),
                playedAt: played
            )
        ]
        let jump: [JumpBackInItem] = [
            .album(AlbumSummary(id: "album", title: "Paper Moons", artist: "Juno Reyes"), playedAt: played),
            .playlist(
                PlaylistSummary(id: "night-drives", name: "Night Drives", songCount: 32, duration: 7_200),
                playedAt: played),
        ]

        await SavedPages.save(recent, accountID: accountID, key: "home.recent", store: store)
        await SavedPages.save(jump, accountID: accountID, key: "home.jump", store: store)

        #expect(
            await SavedPages.page([RecentPlay].self, accountID: accountID, key: "home.recent", store: store).value
                == recent)
        #expect(
            await SavedPages.page([JumpBackInItem].self, accountID: accountID, key: "home.jump", store: store).value
                == jump)
        // A section that was never saved is the placeholder state, apart from one saved empty.
        #expect(await SavedPages.page([Mix].self, accountID: accountID, key: "home.mixes", store: store).value == nil)
        await SavedPages.save([Mix](), accountID: accountID, key: "home.mixes", store: store)
        #expect(await SavedPages.page([Mix].self, accountID: accountID, key: "home.mixes", store: store).value == [])
    }

    @Test func aPagesKeyFollowsTheChosenMusicLibraries() {
        #expect(SavedPages.key("albums:title", libraries: nil) == "albums:title")
        #expect(SavedPages.key("albums:title", libraries: []) == "albums:title")
        #expect(
            SavedPages.key("albums:title", libraries: ["b", "a"])
                == SavedPages.key("albums:title", libraries: ["a", "b"]))
        #expect(
            SavedPages.key("albums:title", libraries: ["a"]) != SavedPages.key("albums:title", libraries: ["a", "b"]))
        #expect(SavedPages.key("albums:title", libraries: ["a"]) != "albums:title")
    }
}

private struct SavedPageSnapshot: Codable, Equatable, Sendable {
    let revision: Int
    let titles: [String]
}

private func savedPageValue(revision: Int) -> SavedPageSnapshot {
    SavedPageSnapshot(revision: revision, titles: ["Song", "Été"])
}

private func savedAlbums(_ range: Range<Int>) -> [AlbumSummary] {
    range.map {
        AlbumSummary(id: "album-\($0)", title: "Album \($0)", artist: "Artist", year: 2_000 + $0 % 20, songCount: 10)
    }
}

private func savedPagesDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appending(path: "Saved Pages \(UUID().uuidString)", directoryHint: .isDirectory)
}
