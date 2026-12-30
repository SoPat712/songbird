import Foundation
import GRDB
import SongbirdModels

private struct ItemFactsRecord: Codable, FetchableRecord, PersistableRecord {
    static var databaseTableName: String { "itemFacts" }

    var accountId: UUID
    var id: String
    var isExternal: Bool
    var canonicalRecordingId: String?
    var isOnlyAtProvider: Bool
    var providerId: String?
    var providerName: String?
    var providerIconURL: String?
    var providerGlyphURL: String?
    var explicit: Bool?
    var accessOrder: Int64

    init(_ facts: ItemFacts, accountId: UUID, accessOrder: Int64) {
        self.accountId = accountId
        id = facts.id
        isExternal = facts.isExternal
        canonicalRecordingId = facts.canonicalRecordingId
        isOnlyAtProvider = facts.isOnlyAtProvider
        providerId = facts.provider?.id
        providerName = facts.provider?.name
        providerIconURL = facts.provider?.iconURL?.absoluteString
        providerGlyphURL = facts.provider?.glyphURL?.absoluteString
        explicit = facts.explicit
        self.accessOrder = accessOrder
    }

    var facts: ItemFacts {
        let provider: AllstarrProvider?
        if let providerId, let providerName {
            provider = AllstarrProvider(
                id: providerId, name: providerName,
                iconURL: providerIconURL.flatMap(URL.init(string:)),
                glyphURL: providerGlyphURL.flatMap(URL.init(string:))
            )
        } else {
            provider = nil
        }
        var facts = ItemFacts(
            id: id, isExternal: isExternal, canonicalRecordingId: canonicalRecordingId, isrc: nil,
            provider: provider, audio: nil, explicit: explicit, saved: false,
            keep: .init(state: .none, progress: nil), match: nil,
            lyrics: .init(available: false, format: nil, source: nil)
        )
        facts.isOnlyAtProvider = isOnlyAtProvider
        return facts
    }
}

extension AppDatabase {
    /// Restores an account's row display facts, from oldest to most recently saved.
    /// Fields beyond source, recording, provider, and explicit metadata have safe empty defaults.
    public func itemFacts(accountId: UUID) async throws -> [ItemFacts] {
        try await writer.read { db in
            try ItemFactsRecord
                .filter(Column("accountId") == accountId)
                .order(Column("accessOrder"))
                .fetchAll(db)
                .map(\.facts)
        }
    }

    /// Saves row display facts and removes specified ids atomically, keeping the latest 2,048.
    /// A deleted account is ignored; only source, recording, provider, and explicit metadata
    /// are retained.
    public func saveItemFacts(_ facts: [ItemFacts], accountId: UUID, removing ids: [String] = []) async throws {
        guard !facts.isEmpty || !ids.isEmpty else { return }
        try await writer.write { db in
            guard try Int.fetchOne(db, sql: "SELECT 1 FROM account WHERE id = ?", arguments: [accountId]) != nil else {
                return
            }
            for id in ids {
                _ =
                    try ItemFactsRecord
                    .filter(Column("accountId") == accountId && Column("id") == id)
                    .deleteAll(db)
            }
            var accessOrder =
                try Int64.fetchOne(
                    db,
                    sql: "SELECT COALESCE(MAX(accessOrder), 0) FROM itemFacts WHERE accountId = ?",
                    arguments: [accountId]
                ) ?? 0
            for fact in facts {
                accessOrder += 1
                try ItemFactsRecord(fact, accountId: accountId, accessOrder: accessOrder).save(db)
            }
            try db.execute(
                sql: """
                    DELETE FROM itemFacts
                    WHERE accountId = ? AND id IN (
                        SELECT id FROM itemFacts WHERE accountId = ?
                        ORDER BY accessOrder DESC LIMIT -1 OFFSET 2048
                    )
                    """,
                arguments: [accountId, accountId]
            )
        }
    }

    /// Removes selected row display facts, or all of an account's facts when ids are nil.
    public func deleteItemFacts(accountId: UUID, ids: [String]? = nil) async throws {
        if let ids, ids.isEmpty { return }
        try await writer.write { db in
            let request = ItemFactsRecord.filter(Column("accountId") == accountId)
            if let ids {
                for id in ids {
                    _ = try request.filter(Column("id") == id).deleteAll(db)
                }
            } else {
                _ = try request.deleteAll(db)
            }
        }
    }
}
