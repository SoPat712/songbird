import Foundation
import GRDB
import SongbirdModels
import Synchronization

/// Songbird's on-device database. Access tokens are never stored here (they live in the Keychain).
public final class AppDatabase: Sendable {
    let writer: any DatabaseWriter
    /// The app, its downloads and its song facts each open the file at launch. Two that found the same step missing
    /// would both run it, and the second would fail on tables that are there by then.
    private static let migrating = Mutex(())

    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrate(writer, with: Self.migrator)
    }

    static func migrate(_ writer: any DatabaseWriter, with migrator: DatabaseMigrator) throws {
        try migrating.withLock { _ in try migrator.migrate(writer) }
    }

    /// The database in Application Support, created on first use.
    public static func makeShared() throws -> AppDatabase {
        let support = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return try makeShared(in: support)
    }

    /// The database in `directory`/Database, created on first use.
    static func makeShared(in directory: URL) throws -> AppDatabase {
        let folder = directory.appending(path: "Database", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var config = Configuration()
        config.foreignKeysEnabled = true
        // A just-terminated launch or a background task can hold the file briefly; wait instead of failing.
        config.busyMode = .timeout(5)
        // "Application Support" has a space; SQLite needs the plain path, not the percent-encoded one.
        let path = folder.appending(path: "songbird.sqlite").path(percentEncoded: false)
        let queue = try opening.withLock { _ in try DatabasePool(path: path, configuration: config) }
        return try AppDatabase(queue)
    }

    /// One opener at a time. A new file is switched to write-ahead logging as it is opened, and SQLite refuses that at
    /// once, whatever the busy timeout, while another connection is in the middle of the same switch. The app, its
    /// downloads and its song facts all open the file on the first launch.
    private static let opening = Mutex(())

    /// An empty in-memory database for tests and previews.
    public static func makeInMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue())
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-accounts") { db in
            try db.create(table: "account") { t in
                t.primaryKey("id", .text)
                t.column("serverId", .text).notNull()
                t.column("serverName", .text).notNull()
                t.column("userId", .text).notNull()
                t.column("userName", .text).notNull()
                t.column("addresses", .jsonText).notNull()
                t.column("isAllstarr", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["serverId", "userId"])
            }
            try db.create(table: "setting") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }
        }
        migrator.registerMigration("v2-account-transport-security") { db in
            try db.alter(table: "account") { table in
                table.add(column: "allowsInsecureHTTP", .boolean).notNull().defaults(to: false)
                table.add(column: "insecureHTTPHosts", .jsonText).notNull().defaults(to: "[]")
            }
        }
        migrator.registerMigration("v3-item-facts") { db in
            try db.create(table: "itemFacts") { table in
                table.column("accountId", .blob).notNull()
                    .references("account", column: "id", onDelete: .cascade)
                table.column("id", .text).notNull()
                table.column("isExternal", .boolean).notNull()
                table.column("providerId", .text)
                table.column("providerName", .text)
                table.column("providerIconURL", .text)
                table.column("providerGlyphURL", .text)
                table.column("explicit", .boolean)
                table.column("accessOrder", .integer).notNull()
                table.primaryKey(["accountId", "id"])
            }
        }
        migrator.registerMigration("v4-account-music-library") { db in
            try db.alter(table: "account") { table in
                table.add(column: "musicLibrary", .jsonText)
                table.add(column: "hasAskedForMusicLibrary", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v5-item-facts-recording") { db in
            try db.alter(table: "itemFacts") { table in table.add(column: "canonicalRecordingId", .text) }
            // Rows saved before don't say whether a song is known on several services; the server is asked again.
            try db.execute(sql: "DELETE FROM itemFacts")
        }
        migrator.registerMigration("v6-item-facts-single-service") { db in
            try db.alter(table: "itemFacts") { table in
                table.add(column: "isOnlyAtProvider", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v7-song-origins") { db in
            try db.create(table: "songOrigin") { table in
                table.column("accountId", .blob).notNull()
                    .references("account", column: "id", onDelete: .cascade)
                table.column("id", .text).notNull()
                table.column("providerId", .text).notNull()
                table.column("providerName", .text).notNull()
                table.column("providerIconURL", .text)
                table.column("providerGlyphURL", .text)
                table.column("savedAt", .datetime).notNull()
                table.primaryKey(["accountId", "id"])
            }
        }
        migrator.registerMigration("v8-earlier-queues") { db in
            try db.create(table: "earlierQueue") { table in
                table.primaryKey("id", .blob)
                table.column("accountId", .blob).notNull().indexed()
                    .references("account", column: "id", onDelete: .cascade)
                table.column("source", .text)
                table.column("stoppedAt", .datetime).notNull()
                table.column("summary", .blob).notNull()
                // Last, and by far the largest: SQLite reads a row only as far as the columns asked for.
                table.column("queue", .blob).notNull()
            }
        }
        return migrator
    }
}

// MARK: - Accounts

// Account ids are stored with GRDB's default UUID encoding (16-byte blobs). Look rows up with
// `id:` (or a UUID), never with `uuidString`, which matches nothing.
extension Account: @retroactive FetchableRecord, @retroactive PersistableRecord {
    public static var databaseTableName: String { "account" }
}

extension AppDatabase {
    public func accounts() throws -> [Account] {
        try writer.read { db in
            try Account.order(Column("createdAt")).fetchAll(db)
        }
    }

    /// Inserts the account, or updates the existing one for the same server and user.
    @discardableResult
    public func save(_ account: Account) throws -> Account {
        try writer.write { db in
            if var existing =
                try Account
                .filter(Column("serverId") == account.serverId && Column("userId") == account.userId)
                .fetchOne(db)
            {
                existing.serverName = account.serverName
                existing.userName = account.userName
                existing.addresses = Self.merge(existing.addresses, account.addresses)
                existing.isAllstarr = account.isAllstarr
                if account.allowsInsecureHTTP {
                    for host in account.insecureHTTPHosts where !existing.insecureHTTPHosts.contains(host) {
                        existing.insecureHTTPHosts.append(host)
                    }
                }
                existing.allowsInsecureHTTP = !existing.insecureHTTPHosts.isEmpty
                try existing.update(db)
                return existing
            }
            var saved = account
            if !saved.allowsInsecureHTTP { saved.insecureHTTPHosts = [] }
            saved.allowsInsecureHTTP = !saved.insecureHTTPHosts.isEmpty
            try saved.insert(db)
            return saved
        }
    }

    /// Saves the addresses an account's server is reached at and leaves the rest of it as stored.
    @discardableResult
    public func saveAddresses(_ addresses: [URL], accountId: UUID) async throws -> Account? {
        try await writer.write { db in
            guard var account = try Account.fetchOne(db, id: accountId) else { return nil }
            account.addresses = addresses
            try account.update(db)
            return account
        }
    }

    /// Saves an account's music library choice and leaves the rest of it as stored, since `save`
    /// keeps a returning sign-in's choice.
    @discardableResult
    public func saveMusicLibraries(_ libraries: [MusicLibrary], asked: Bool, accountId: UUID) throws -> Account? {
        try writer.write { db in
            guard var account = try Account.fetchOne(db, id: accountId) else { return nil }
            account.musicLibraries = libraries
            account.hasAskedForMusicLibrary = asked
            try account.update(db)
            return account
        }
    }

    /// Deletes the account with everything kept under it, the queue it last played included. That one is a setting, which
    /// the account's row doesn't take along.
    public func delete(accountId: UUID) throws {
        try writer.write { db in
            _ = try Account.deleteOne(db, id: accountId)
            try db.execute(
                sql: "DELETE FROM setting WHERE key IN (?, ?)",
                arguments: ["queue.\(accountId.uuidString)", "queuePosition.\(accountId.uuidString)"])
        }
    }

    public var currentAccountId: UUID? {
        get throws {
            try writer.read { db in
                try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = 'currentAccountId'")
                    .flatMap(UUID.init(uuidString:))
            }
        }
    }

    public func setCurrentAccountId(_ id: UUID?) throws {
        try writer.write { db in
            if let id {
                try db.execute(
                    sql:
                        "INSERT INTO setting (key, value) VALUES ('currentAccountId', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                    arguments: [id.uuidString]
                )
            } else {
                try db.execute(sql: "DELETE FROM setting WHERE key = 'currentAccountId'")
            }
        }
    }

    private static func merge(_ old: [URL], _ new: [URL]) -> [URL] {
        var result = new
        for url in old where !result.contains(url) {
            result.append(url)
        }
        return result
    }
}
