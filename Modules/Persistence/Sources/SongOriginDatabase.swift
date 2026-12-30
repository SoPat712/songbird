import Foundation
import GRDB
import SongbirdModels

/// The streaming service a song's sound last came from.
private struct SongOriginRecord: Codable, FetchableRecord, PersistableRecord {
    static var databaseTableName: String { "songOrigin" }

    var accountId: UUID
    var id: String
    var providerId: String
    var providerName: String
    var providerIconURL: String?
    var providerGlyphURL: String?
    var savedAt: Date

    var provider: AllstarrProvider {
        AllstarrProvider(
            id: providerId, name: providerName, iconURL: providerIconURL.flatMap(URL.init(string:)),
            glyphURL: providerGlyphURL.flatMap(URL.init(string:)))
    }
}

extension AppDatabase {
    /// The service each of an account's songs last came from, by the song's id.
    public func songOrigins(accountId: UUID) async throws -> [String: AllstarrProvider] {
        try await writer.read { db in
            let records = try SongOriginRecord.filter(Column("accountId") == accountId).fetchAll(db)
            return Dictionary(records.map { ($0.id, $0.provider) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// Saves where a song's sound came from, or forgets it, keeping the latest `limit` of the account. A deleted
    /// account is ignored.
    public func saveSongOrigin(
        _ provider: AllstarrProvider?, for itemId: String, accountId: UUID, at date: Date = .now, limit: Int = 10_000
    ) async throws {
        try await writer.write { db in
            guard try Int.fetchOne(db, sql: "SELECT 1 FROM account WHERE id = ?", arguments: [accountId]) != nil else {
                return
            }
            guard let provider else {
                _ =
                    try SongOriginRecord
                    .filter(Column("accountId") == accountId && Column("id") == itemId)
                    .deleteAll(db)
                return
            }
            try SongOriginRecord(
                accountId: accountId, id: itemId, providerId: provider.id, providerName: provider.name,
                providerIconURL: provider.iconURL?.absoluteString, providerGlyphURL: provider.glyphURL?.absoluteString,
                savedAt: date
            ).save(db)
            try db.execute(
                sql: """
                    DELETE FROM songOrigin
                    WHERE accountId = ? AND id IN (
                        SELECT id FROM songOrigin WHERE accountId = ?
                        ORDER BY savedAt DESC LIMIT -1 OFFSET ?
                    )
                    """,
                arguments: [accountId, accountId, limit])
        }
    }
}
