import Foundation
import GRDB

/// A queue played before the current one. A list needs only its summary; its songs are read when it is brought back.
public struct EarlierQueueRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public static var databaseTableName: String { "earlierQueue" }

    var id: UUID
    var accountId: UUID
    /// The album, playlist or other list it was started from; nil for one put together by hand.
    var source: String?
    var stoppedAt: Date
    var summary: Data
    var queue: Data

    public init(id: UUID, accountId: UUID, source: String?, stoppedAt: Date, summary: Data, queue: Data) {
        self.id = id
        self.accountId = accountId
        self.source = source
        self.stoppedAt = stoppedAt
        self.summary = summary
        self.queue = queue
    }
}

extension AppDatabase {
    /// The summaries of an account's earlier queues, newest first.
    public func earlierQueueSummaries(accountId: UUID) throws -> [Data] {
        try writer.read { db in
            try Data.fetchAll(
                db,
                sql: "SELECT summary FROM earlierQueue WHERE accountId = ? ORDER BY stoppedAt DESC, rowid DESC",
                arguments: [accountId])
        }
    }

    /// An earlier queue as it was saved, songs and all.
    public func earlierQueue(id: UUID) throws -> Data? {
        try writer.read { db in
            try Data.fetchOne(db, sql: "SELECT queue FROM earlierQueue WHERE id = ?", arguments: [id])
        }
    }

    /// Saves an earlier queue in place of the one from the same source, unless that is `spared`, and keeps the
    /// account's latest `limit`. A deleted account is ignored.
    public func saveEarlierQueue(_ record: EarlierQueueRecord, sparing spared: UUID? = nil, limit: Int = 10) throws {
        try writer.write { db in
            let account = record.accountId
            guard try Int.fetchOne(db, sql: "SELECT 1 FROM account WHERE id = ?", arguments: [account]) != nil else {
                return
            }
            if let source = record.source {
                try db.execute(
                    sql: "DELETE FROM earlierQueue WHERE accountId = ? AND source = ? AND id IS NOT ?",
                    arguments: [account, source, spared])
            }
            try record.insert(db)
            try db.execute(
                sql: """
                    DELETE FROM earlierQueue
                    WHERE accountId = ? AND id IN (
                        SELECT id FROM earlierQueue WHERE accountId = ?
                        ORDER BY stoppedAt DESC, rowid DESC LIMIT -1 OFFSET ?
                    )
                    """,
                arguments: [account, account, limit])
        }
    }

    public func deleteEarlierQueue(id: UUID) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM earlierQueue WHERE id = ?", arguments: [id])
        }
    }
}
