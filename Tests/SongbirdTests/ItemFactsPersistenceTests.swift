import Foundation
import GRDB
import SongbirdModels
import Testing

@testable import Persistence

struct ItemFactsPersistenceTests {
    @Test func projectedFieldsRoundTripWithSafeDefaults() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = try await insertAccount(in: database)
        var external = facts("external", provider: provider, explicit: true)
        external.isOnlyAtProvider = true
        let library = facts("library", isExternal: false, explicit: false)
        let unknown = facts("unknown")
        try await database.saveItemFacts([external, library, unknown], accountId: accountId)

        let reopened = try AppDatabase(database.writer)
        let restored = try await reopened.itemFacts(accountId: accountId)
        #expect(restored.map(\.id) == ["external", "library", "unknown"])
        let restoredExternal = try #require(restored.first)
        #expect(restoredExternal.isExternal)
        #expect(restoredExternal.provider == provider)
        #expect(restoredExternal.explicit == true)
        #expect(restoredExternal.canonicalRecordingId == "recording")
        #expect(restoredExternal.isOnlyAtProvider)
        #expect(restoredExternal.isrc == nil)
        #expect(restoredExternal.audio == nil)
        #expect(!restoredExternal.saved)
        #expect(restoredExternal.keep == .init(state: .none, progress: nil))
        #expect(restoredExternal.match == nil)
        #expect(restoredExternal.lyrics == .init(available: false, format: nil, source: nil))
        let restoredLibrary = try #require(restored.first { $0.id == "library" })
        #expect(!restoredLibrary.isExternal)
        #expect(!restoredLibrary.isOnlyAtProvider)
        #expect(restoredLibrary.provider == nil)
        #expect(restoredLibrary.explicit == false)
        let restoredUnknown = try #require(restored.first { $0.id == "unknown" })
        #expect(restoredUnknown.provider == nil)
        #expect(restoredUnknown.explicit == nil)
    }

    /// Facts saved by an earlier version don't say whether a song is matched, so they are asked for again.
    @Test func factsOfAnEarlierVersionAreForgottenAndNewOnesKept() async throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v4-account-music-library")
        let account = Account(
            serverId: "server", serverName: "Music", userId: "listener", userName: "listener",
            addresses: [URL(string: "https://music.example")!], isAllstarr: true
        )
        let accountId = account.id
        try await queue.write { db in
            try account.insert(db)
            try db.execute(
                sql: "INSERT INTO itemFacts (accountId, id, isExternal, accessOrder) VALUES (?, 'old', 1, 1)",
                arguments: [accountId])
        }

        let database = try AppDatabase(queue)
        #expect(try await database.itemFacts(accountId: accountId).isEmpty)
        #expect(try database.accounts().map(\.id) == [accountId])
        try await database.saveItemFacts([facts("new")], accountId: accountId)
        #expect(try await database.itemFacts(accountId: accountId).map(\.canonicalRecordingId) == ["recording"])
    }

    @Test func upsertReplacesProjectionAndClearsOptionalFields() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = try await insertAccount(in: database)
        try await database.saveItemFacts([facts("song", provider: provider, explicit: true)], accountId: accountId)
        try await database.saveItemFacts([facts("song", isExternal: false)], accountId: accountId)

        let restored = try await database.itemFacts(accountId: accountId)
        #expect(restored.count == 1)
        let song = try #require(restored.first)
        #expect(!song.isExternal)
        #expect(song.provider == nil)
        #expect(song.explicit == nil)
    }

    @Test func identicalItemIdsAreIsolatedByAccount() async throws {
        let database = try AppDatabase.makeInMemory()
        let firstId = try await insertAccount(in: database, user: "first")
        let secondId = try await insertAccount(in: database, user: "second")
        try await database.saveItemFacts([facts("song", provider: provider, explicit: true)], accountId: firstId)
        try await database.saveItemFacts([facts("song", isExternal: false, explicit: false)], accountId: secondId)

        let first = try await database.itemFacts(accountId: firstId)
        let second = try await database.itemFacts(accountId: secondId)
        #expect(first.first?.provider == provider)
        #expect(first.first?.explicit == true)
        #expect(second.first?.provider == nil)
        #expect(second.first?.explicit == false)
        #expect(second.first?.isExternal == false)
    }

    @Test func songOriginsKeepTheLatestOfEachAccountAndLeaveWithIt() async throws {
        let database = try AppDatabase.makeInMemory()
        let firstId = try await insertAccount(in: database, user: "first")
        let secondId = try await insertAccount(in: database, user: "second")
        for (index, song) in ["one", "two", "three"].enumerated() {
            try await database.saveSongOrigin(
                provider, for: song, accountId: firstId, at: Date(timeIntervalSince1970: Double(index)), limit: 2)
        }
        try await database.saveSongOrigin(provider, for: "one", accountId: secondId)
        #expect(try await database.songOrigins(accountId: firstId) == ["two": provider, "three": provider])
        try await database.saveSongOrigin(nil, for: "two", accountId: firstId)
        #expect(try await database.songOrigins(accountId: firstId).keys.sorted() == ["three"])

        try database.delete(accountId: firstId)
        try await database.saveSongOrigin(provider, for: "late", accountId: firstId)
        #expect(try await database.songOrigins(accountId: firstId).isEmpty)
        #expect(try await database.songOrigins(accountId: secondId).keys.sorted() == ["one"])
    }

    @Test func accountDeletionCascadesAndLateWritesCannotRestoreFacts() async throws {
        let database = try AppDatabase.makeInMemory()
        let deletedId = try await insertAccount(in: database, user: "deleted")
        let retainedId = try await insertAccount(in: database, user: "retained")
        try await database.saveItemFacts([facts("song")], accountId: deletedId)
        try await database.saveItemFacts([facts("song")], accountId: retainedId)

        try database.delete(accountId: deletedId)
        let afterDeletion = try await database.itemFacts(accountId: deletedId)
        #expect(afterDeletion.isEmpty)
        try await database.saveItemFacts([facts("late")], accountId: deletedId)
        try await database.saveItemFacts([facts("unknown")], accountId: UUID())
        let afterLateWrite = try await database.itemFacts(accountId: deletedId)
        let retained = try await database.itemFacts(accountId: retainedId)
        let rowCount = try await database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM itemFacts")
        }
        #expect(afterLateWrite.isEmpty)
        #expect(retained.map(\.id) == ["song"])
        #expect(rowCount == 1)
    }

    @Test func deletesSelectedIdsAndClearsOnlyTheRequestedAccount() async throws {
        let database = try AppDatabase.makeInMemory()
        let firstId = try await insertAccount(in: database, user: "first")
        let secondId = try await insertAccount(in: database, user: "second")
        try await database.saveItemFacts([facts("one"), facts("two"), facts("three")], accountId: firstId)
        try await database.saveItemFacts([facts("one")], accountId: secondId)

        try await database.deleteItemFacts(accountId: firstId, ids: [])
        let afterEmptyDeletion = try await database.itemFacts(accountId: firstId)
        #expect(afterEmptyDeletion.count == 3)
        try await database.deleteItemFacts(accountId: firstId, ids: ["two", "missing"])
        let afterSelectedDeletion = try await database.itemFacts(accountId: firstId)
        #expect(afterSelectedDeletion.map(\.id) == ["one", "three"])
        try await database.deleteItemFacts(accountId: firstId)
        let afterClear = try await database.itemFacts(accountId: firstId)
        let second = try await database.itemFacts(accountId: secondId)
        #expect(afterClear.isEmpty)
        #expect(second.map(\.id) == ["one"])
    }

    @Test func savingCanRemoveMissingIdsInTheSameTransaction() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = try await insertAccount(in: database)
        try await database.saveItemFacts([facts("old"), facts("retained")], accountId: accountId)
        try await database.saveItemFacts([facts("new")], accountId: accountId, removing: ["old"])
        let afterSave = try await database.itemFacts(accountId: accountId)
        #expect(afterSave.map(\.id) == ["retained", "new"])

        try await database.saveItemFacts([], accountId: accountId, removing: ["retained"])
        let afterRemoval = try await database.itemFacts(accountId: accountId)
        #expect(afterRemoval.map(\.id) == ["new"])
    }

    @Test func retainsTheLatest2048FactsPerAccountAndRefreshesTheirOrder() async throws {
        let database = try AppDatabase.makeInMemory()
        let firstId = try await insertAccount(in: database, user: "first")
        let secondId = try await insertAccount(in: database, user: "second")
        try await database.saveItemFacts((0..<2_050).map { facts("song-\($0)") }, accountId: firstId)
        try await database.saveItemFacts([facts("other")], accountId: secondId)
        let bounded = try await database.itemFacts(accountId: firstId)
        #expect(bounded.count == 2_048)
        #expect(bounded.first?.id == "song-2")
        #expect(bounded.last?.id == "song-2049")

        try await database.saveItemFacts([facts("song-2"), facts("latest")], accountId: firstId)
        let refreshed = try await database.itemFacts(accountId: firstId)
        let otherAccount = try await database.itemFacts(accountId: secondId)
        #expect(refreshed.count == 2_048)
        #expect(refreshed.first?.id == "song-4")
        #expect(refreshed.suffix(2).map(\.id) == ["song-2", "latest"])
        #expect(otherAccount.map(\.id) == ["other"])
    }

    private func insertAccount(in database: AppDatabase, user: String = "listener") async throws -> UUID {
        let account = Account(
            serverId: "server", serverName: "Music", userId: user, userName: user,
            addresses: [URL(string: "https://music.example")!], isAllstarr: true
        )
        try await database.writer.write { db in
            try account.insert(db)
        }
        return account.id
    }

    private var provider: AllstarrProvider {
        AllstarrProvider(
            id: "catalog", name: "Catalog",
            iconURL: URL(string: "https://music.example/providers/catalog/icon"),
            glyphURL: URL(string: "https://music.example/providers/catalog/glyph")
        )
    }

    private func facts(
        _ id: String, isExternal: Bool = true, provider: AllstarrProvider? = nil, explicit: Bool? = nil
    ) -> ItemFacts {
        ItemFacts(
            id: id, isExternal: isExternal, canonicalRecordingId: "recording", isrc: "USABC2600001",
            provider: provider, audio: .init(codec: "flac", bitDepth: 24, sampleRate: 96_000, bitrate: 2_304_000),
            explicit: explicit, saved: true, keep: .init(state: .kept, progress: 1),
            match: .init(state: "matched", confidence: 0.99, authority: "personal"),
            lyrics: .init(available: true, format: .word, source: "server")
        )
    }
}
