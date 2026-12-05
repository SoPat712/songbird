import Foundation
import GRDB

/// A persisted download and the information needed to resume or retry it.
public struct DownloadRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    /// The account that owns the local file.
    public var accountId: UUID
    /// The server's song id within the account.
    public var itemId: String
    /// The serialized queue, transfer, completed or failed state.
    public var state: String
    /// Encoded bytes received so far, or the completed file size.
    public var bytes: Int64
    /// The download quality requested when the song was queued.
    public var quality: String
    /// A path relative to the Downloads directory, present after completion.
    public var path: String?
    /// The first time the song was queued.
    public var addedAt: Date
    /// The song's album id, when supplied by the server.
    public var albumId: String?
    /// A playlist that requested this file; complete membership lives in downloadCollection.
    public var playlistId: String?
    /// JSON song metadata retained for offline browsing.
    public var metadata: Data
    /// A fraction from zero to one, or negative when content length is unknown.
    public var progress: Double
    /// Transfers attempted since the listener last requested a retry.
    public var attempts: Int
    /// The earliest time another automatic attempt may start.
    public var retryAt: Date?
    /// The attempt whose background-session callbacks may update this record.
    public var taskId: UUID?

    /// The table containing downloads, keyed by account and item.
    public static var databaseTableName: String { "download" }

    /// Creates a download record with optional progress and retry information.
    public init(
        accountId: UUID,
        itemId: String,
        state: String,
        bytes: Int64 = 0,
        quality: String,
        path: String? = nil,
        addedAt: Date = Date(),
        albumId: String? = nil,
        playlistId: String? = nil,
        metadata: Data,
        progress: Double = 0,
        attempts: Int = 0,
        retryAt: Date? = nil,
        taskId: UUID? = nil
    ) {
        self.accountId = accountId
        self.itemId = itemId
        self.state = state
        self.bytes = bytes
        self.quality = quality
        self.path = path
        self.addedAt = addedAt
        self.albumId = albumId
        self.playlistId = playlistId
        self.metadata = metadata
        self.progress = progress
        self.attempts = attempts
        self.retryAt = retryAt
        self.taskId = taskId
    }
}

/// A downloaded album or playlist and its ordered item membership.
public struct DownloadCollectionRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    /// The account that keeps the collection downloaded.
    public var accountId: UUID
    /// The server or local collection id.
    public var id: String
    /// Album, playlist, saved songs or individually downloaded songs.
    public var kind: String
    /// The collection's display name.
    public var title: String
    /// The type, artist or song-count description.
    public var subtitle: String
    /// Artwork supplied by the server.
    public var artworkURL: URL?
    /// Ordered song ids belonging to this downloaded collection.
    public var itemIds: [String]
    /// When the collection was first downloaded.
    public var addedAt: Date

    /// The table containing download collections, keyed by account, id, and kind.
    public static var databaseTableName: String { "downloadCollection" }

    /// Creates a collection record whose item membership is stored as JSON.
    public init(
        accountId: UUID,
        id: String,
        kind: String,
        title: String,
        subtitle: String,
        artworkURL: URL? = nil,
        itemIds: [String] = [],
        addedAt: Date = Date()
    ) {
        self.accountId = accountId
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.itemIds = itemIds
        self.addedAt = addedAt
    }
}

/// A playback report awaiting delivery to its account's server.
public struct PendingReportRecord: Codable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    /// The identity of this individual event.
    public var id: UUID
    /// The account whose server must receive the event.
    public var accountId: UUID
    /// The original playback session, shared by start, progress and stop events.
    public var sessionId: String
    /// The song played during the session.
    public var itemId: String
    /// The playback-start, progress or stop event kind.
    public var kind: String
    /// Position in the song's original timeline, in seconds.
    public var position: Double
    /// Whether playback was paused at the time of the event.
    public var isPaused: Bool
    /// The server's direct-play or transcode method name.
    public var method: String
    /// When the event entered the durable queue.
    public var createdAt: Date
    /// The song's length in seconds, when known: a server that counts plays by how much was heard needs it when the
    /// report is delivered later.
    public var duration: Double?

    /// The table containing pending reports, keyed by report id.
    public static var databaseTableName: String { "pendingReport" }

    /// Creates a report to enqueue for later delivery.
    public init(
        id: UUID = UUID(),
        accountId: UUID,
        sessionId: String,
        itemId: String,
        kind: String,
        position: Double,
        isPaused: Bool,
        method: String,
        createdAt: Date = Date(),
        duration: Double? = nil
    ) {
        self.id = id
        self.accountId = accountId
        self.sessionId = sessionId
        self.itemId = itemId
        self.kind = kind
        self.position = position
        self.isPaused = isPaused
        self.method = method
        self.createdAt = createdAt
        self.duration = duration
    }
}

public extension AppDatabase {
    /// Adds download storage without changing existing account or setting tables.
    /// Call this before using the download and pending-report APIs.
    func migrateDownloads() throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v2-downloads") { db in
            try db.create(table: "download") { table in
                table.column("accountId", .blob).notNull()
                table.column("itemId", .text).notNull()
                table.column("state", .text).notNull()
                table.column("bytes", .integer).notNull().defaults(to: 0)
                table.column("quality", .text).notNull()
                table.column("path", .text)
                table.column("addedAt", .datetime).notNull()
                table.column("albumId", .text)
                table.column("playlistId", .text)
                table.column("metadata", .blob).notNull()
                table.column("progress", .double).notNull().defaults(to: 0)
                table.column("attempts", .integer).notNull().defaults(to: 0)
                table.column("retryAt", .datetime)
                table.column("taskId", .blob)
                table.primaryKey(["accountId", "itemId"])
            }
            try db.create(table: "downloadCollection") { table in
                table.column("accountId", .blob).notNull()
                table.column("id", .text).notNull()
                table.column("kind", .text).notNull()
                table.column("title", .text).notNull()
                table.column("subtitle", .text).notNull()
                table.column("artworkURL", .text)
                table.column("itemIds", .jsonText).notNull()
                table.column("addedAt", .datetime).notNull()
                table.primaryKey(["accountId", "id", "kind"])
            }
            try db.create(table: "pendingReport") { table in
                table.primaryKey("id", .blob)
                table.column("accountId", .blob).notNull().indexed()
                table.column("sessionId", .text).notNull()
                table.column("itemId", .text).notNull()
                table.column("kind", .text).notNull()
                table.column("position", .double).notNull()
                table.column("isPaused", .boolean).notNull()
                table.column("method", .text).notNull()
                table.column("createdAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v3-pending-report-duration") { db in
            try db.alter(table: "pendingReport") { table in
                table.add(column: "duration", .double)
            }
        }
        try migrator.migrate(writer)
    }

    /// Returns downloads in creation order, optionally restricted to one account.
    func downloadRecords(accountId: UUID? = nil) throws -> [DownloadRecord] {
        try writer.read { db in
            let request = DownloadRecord.order(Column("addedAt"), Column("itemId"))
            if let accountId {
                return try request.filter(Column("accountId") == accountId).fetchAll(db)
            }
            return try request.fetchAll(db)
        }
    }

    /// Inserts a download or updates the download with the same account and item.
    func saveDownload(_ record: DownloadRecord) throws {
        try saveDownloads([record])
    }

    /// Saves downloads and their optional collection together in one transaction.
    func saveDownloads(_ records: [DownloadRecord], collection: DownloadCollectionRecord? = nil) throws {
        guard !records.isEmpty || collection != nil else { return }
        try writer.write { db in
            for record in records { try record.save(db) }
            try collection?.save(db)
        }
    }

    /// Deletes the specified item download for an account.
    func deleteDownload(accountId: UUID, itemId: String) throws {
        try deleteDownloads(accountId: accountId, itemIds: [itemId])
    }

    /// Deletes the specified account's item downloads in one transaction.
    func deleteDownloads(accountId: UUID, itemIds: [String]) throws {
        guard !itemIds.isEmpty else { return }
        try writer.write { db in
            for itemId in itemIds {
                _ = try DownloadRecord
                    .filter(Column("accountId") == accountId && Column("itemId") == itemId)
                    .deleteAll(db)
            }
        }
    }

    /// Deletes an account's downloads and collection records in one transaction.
    func deleteDownloads(accountId: UUID) throws {
        try writer.write { db in
            _ = try DownloadRecord.filter(Column("accountId") == accountId).deleteAll(db)
            _ = try DownloadCollectionRecord.filter(Column("accountId") == accountId).deleteAll(db)
        }
    }

    /// Returns an account's downloaded collections in creation order.
    func downloadCollections(accountId: UUID) throws -> [DownloadCollectionRecord] {
        try writer.read { db in
            try DownloadCollectionRecord
                .filter(Column("accountId") == accountId)
                .order(Column("addedAt"), Column("id"), Column("kind"))
                .fetchAll(db)
        }
    }

    /// Inserts a collection or updates the collection with the same account, id, and kind.
    func saveDownloadCollection(_ record: DownloadCollectionRecord) throws {
        try saveDownloadCollections([record])
    }

    /// Saves changed collection memberships in one transaction.
    func saveDownloadCollections(_ records: [DownloadCollectionRecord]) throws {
        guard !records.isEmpty else { return }
        try writer.write { db in
            for record in records { try record.save(db) }
        }
    }

    /// Deletes the specified downloaded collection for an account.
    func deleteDownloadCollection(accountId: UUID, id: String, kind: String) throws {
        try writer.write { db in
            _ = try DownloadCollectionRecord
                .filter(Column("accountId") == accountId && Column("id") == id && Column("kind") == kind)
                .deleteAll(db)
        }
    }

    /// Returns an account's pending reports in their original insertion order.
    func pendingReports(accountId: UUID) throws -> [PendingReportRecord] {
        try writer.read { db in
            try PendingReportRecord.fetchAll(
                db,
                sql: "SELECT * FROM pendingReport WHERE accountId = ? ORDER BY rowid",
                arguments: [accountId]
            )
        }
    }

    /// Appends a pending report; an existing report with the same id is an error.
    func enqueueReport(_ record: PendingReportRecord) throws {
        try writer.write { db in
            try record.insert(db)
        }
    }

    /// Deletes a pending report after it has been delivered or discarded.
    func deletePendingReport(id: UUID) throws {
        try writer.write { db in
            _ = try PendingReportRecord.deleteOne(db, id: id)
        }
    }
}
