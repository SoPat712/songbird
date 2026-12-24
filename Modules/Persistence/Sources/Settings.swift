import Foundation
import GRDB

extension AppDatabase {
    /// Decodes a JSON setting, returning nil when the key has not been saved.
    public func setting<T: Decodable>(_ type: T.Type, forKey key: String) throws -> T? {
        let json = try writer.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key])
        }
        guard let json else { return nil }
        return try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    /// Reads an account's setting, copying the legacy global value or the default on first use.
    public func setting<T: Codable & Sendable>(
        _ type: T.Type, forKey key: String, accountId: UUID, defaultValue: T
    ) throws -> T {
        try writer.write { db in
            let scopedKey = "\(key).\(accountId.uuidString)"
            if let json = try String.fetchOne(
                db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [scopedKey])
            {
                return try JSONDecoder().decode(type, from: Data(json.utf8))
            }
            let legacy = try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key])
            let value = try legacy.map { try JSONDecoder().decode(type, from: Data($0.utf8)) } ?? defaultValue
            let json = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
            try db.execute(sql: "INSERT INTO setting (key, value) VALUES (?, ?)", arguments: [scopedKey, json])
            return value
        }
    }

    /// Stores a setting as JSON text, or removes its key when the value is nil.
    public func setSetting<T: Encodable>(_ value: T?, forKey key: String) throws {
        let json = try value.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try writer.write { db in
            // The same text again changes nothing, so it costs the disk nothing.
            if let json {
                try db.execute(
                    sql: """
                        INSERT INTO setting (key, value) VALUES (?, ?)
                        ON CONFLICT(key) DO UPDATE SET value = excluded.value WHERE value IS NOT excluded.value
                        """,
                    arguments: [key, json]
                )
            } else {
                try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [key])
            }
        }
    }
}
