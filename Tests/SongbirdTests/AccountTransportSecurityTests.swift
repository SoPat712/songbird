import Foundation
import GRDB
import SongbirdModels
import Testing

@testable import Persistence

struct AccountTransportSecurityTests {
    @Test(arguments: [
        ("9.255.255.255", false),
        ("10.0.0.0", true),
        ("10.255.255.255", true),
        ("11.0.0.0", false),
        ("126.255.255.255", false),
        ("127.0.0.0", true),
        ("127.255.255.255", true),
        ("128.0.0.0", false),
        ("169.253.255.255", false),
        ("169.254.0.0", true),
        ("169.254.255.255", true),
        ("169.255.0.0", false),
        ("172.15.255.255", false),
        ("172.16.0.0", true),
        ("172.31.255.255", true),
        ("172.32.0.0", false),
        ("192.167.255.255", false),
        ("192.168.0.0", true),
        ("192.168.255.255", true),
        ("192.169.0.0", false),
        ("0.0.0.0", false),
        ("8.8.8.8", false),
        ("100.64.0.1", false),
        ("255.255.255.255", false),
        ("[::]", false),
        ("[::1]", true),
        ("[::2]", false),
        ("[fbff:ffff:ffff:ffff:ffff:ffff:ffff:ffff]", false),
        ("[fc00::]", true),
        ("[fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff]", true),
        ("[fe00::]", false),
        ("[fe7f:ffff:ffff:ffff:ffff:ffff:ffff:ffff]", false),
        ("[fe80::]", true),
        ("[fe80::1%25en0]", true),
        ("[febf:ffff:ffff:ffff:ffff:ffff:ffff:ffff]", true),
        ("[fec0::]", false),
        ("[2001:4860:4860::8888]", false),
        ("[::ffff:10.0.0.1]", true),
        ("[::ffff:127.0.0.1]", true),
        ("[::ffff:169.254.0.1]", true),
        ("[::ffff:172.16.0.1]", true),
        ("[::ffff:192.168.0.1]", true),
        ("[::ffff:8.8.8.8]", false),
        ("[::ffff:172.32.0.1]", false),
        ("[::ffff:c0a8:1]", true),
        ("localhost", true),
        ("LOCALHOST.", true),
        ("music-server", true),
        ("NAS", true),
        ("music.local", true),
        ("MUSIC.LoCaL.", true),
        ("room.music.local", true),
        ("music.local.example.com", false),
        ("music.example.com", false),
        ("example.com.", false),
    ])
    func classifiesLocalHosts(host: String, isLocal: Bool) throws {
        let address = try #require(URL(string: "http://\(host):8096/library"))
        #expect(address.isPrivateNetworkAddress == isLocal)
    }

    @Test(arguments: [
        "10.0.0.256",
        "10.0.256.1",
        "192.168.999.1",
        "172.16.-1.1",
        "10..0.1",
        "10.0.1",
        "127.1",
        "127",
        "2130706433",
        "0x7f000001",
        "0x08080808",
        "010.0.0.1",
        "192.168.01.1",
        "[::ffff:10.0.0.256]",
        "[fe80:::1]",
        "[fc00::1::2]",
        "[::gggg]",
        "[fe80::1%25]",
        "[fe80::1%25en0%25extra]",
        "-music",
        "music-",
        ".local",
        "music..local",
        "music.local..",
    ])
    func rejectsMalformedAndAlternativeNumericHosts(host: String) {
        #expect(URL(string: "http://\(host)")?.isPrivateNetworkAddress != true)
    }

    @Test func legacyAccountPayloadDefaultsToNoHTTPApproval() throws {
        let original = account(hosts: ["music.example.com"], allowsHTTP: true)
        let data = try JSONEncoder().encode(original)
        var payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        payload.removeValue(forKey: "allowsInsecureHTTP")
        payload.removeValue(forKey: "insecureHTTPHosts")
        let legacyData = try JSONSerialization.data(withJSONObject: payload)

        let decoded = try JSONDecoder().decode(Account.self, from: legacyData)
        #expect(decoded.id == original.id)
        #expect(decoded.addresses == original.addresses)
        #expect(!decoded.allowsInsecureHTTP)
        #expect(decoded.insecureHTTPHosts.isEmpty)
    }

    @Test func explicitApprovalSurvivesCodableRoundTrip() throws {
        let original = account(hosts: ["music.example.com"], allowsHTTP: true)
        let decoded = try JSONDecoder().decode(Account.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
    }

    @Test func legacyDatabaseMigratesWithNoHTTPApproval() throws {
        let writer = try DatabaseQueue()
        var legacyMigrator = DatabaseMigrator()
        legacyMigrator.registerMigration("v1-accounts") { db in
            try db.execute(
                sql: """
                    CREATE TABLE account (
                        id TEXT PRIMARY KEY,
                        serverId TEXT NOT NULL,
                        serverName TEXT NOT NULL,
                        userId TEXT NOT NULL,
                        userName TEXT NOT NULL,
                        addresses TEXT NOT NULL,
                        isAllstarr BOOLEAN NOT NULL DEFAULT 0,
                        createdAt DATETIME NOT NULL,
                        UNIQUE (serverId, userId)
                    );
                    CREATE TABLE setting (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                    """)
        }
        try legacyMigrator.migrate(writer)
        let id = UUID()
        try writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO account
                        (id, serverId, serverName, userId, userName, addresses, isAllstarr, createdAt)
                    VALUES (?, 'legacy-server', 'Music', 'legacy-user', 'Listener', ?, 0, ?)
                    """,
                arguments: [id, #"["http://music.example.com"]"#, Date(timeIntervalSince1970: 1_700_000_000)]
            )
        }

        let database = try AppDatabase(writer)
        let loaded = try #require(database.accounts().first)
        #expect(loaded.id == id)
        #expect(!loaded.allowsInsecureHTTP)
        #expect(loaded.insecureHTTPHosts.isEmpty)
    }

    @Test func explicitApprovalPersistsUnderAFolderWithSpaces() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Account Transport Storage \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try AppDatabase.makeShared(in: folder)
        let saved = try first.save(account(hosts: ["music.example.com"], allowsHTTP: true))

        let reopened = try AppDatabase.makeShared(in: folder)
        let loaded = try #require(reopened.accounts().first)
        #expect(loaded == saved)
        #expect(loaded.allowsInsecureHTTP)
        #expect(loaded.insecureHTTPHosts == ["music.example.com"])
    }

    @Test func mergingAccountsPreservesOnlyExplicitHostApprovals() throws {
        let database = try AppDatabase.makeInMemory()
        let first = try database.save(account(hosts: ["music.example.com"], allowsHTTP: true))

        var unapproved = account(hosts: ["unapproved.example.com"], allowsHTTP: false)
        unapproved.addresses = [try #require(URL(string: "http://unapproved.example.com"))]
        let second = try database.save(unapproved)
        #expect(second.id == first.id)
        #expect(second.allowsInsecureHTTP)
        #expect(second.insecureHTTPHosts == ["music.example.com"])
        #expect(second.addresses.contains { $0.host() == "unapproved.example.com" })

        let third = try database.save(account(hosts: ["other.example.com", "music.example.com"], allowsHTTP: true))
        #expect(third.insecureHTTPHosts == ["music.example.com", "other.example.com"])
        #expect(third.allowsInsecureHTTP)

        let fourth = try database.save(account(hosts: [], allowsHTTP: true))
        #expect(fourth.insecureHTTPHosts == third.insecureHTTPHosts)
        #expect(try database.accounts().first?.insecureHTTPHosts == third.insecureHTTPHosts)
    }

    @Test func booleanAloneNeverApprovesAnAddress() throws {
        let database = try AppDatabase.makeInMemory()
        let saved = try database.save(account(hosts: [], allowsHTTP: true))
        #expect(!saved.allowsInsecureHTTP)
        #expect(saved.insecureHTTPHosts.isEmpty)

        let merged = try database.save(account(hosts: ["unapproved.example.com"], allowsHTTP: false))
        #expect(!merged.allowsInsecureHTTP)
        #expect(merged.insecureHTTPHosts.isEmpty)
    }

    @Test func disabledApprovalIsDiscardedOnInsert() throws {
        let database = try AppDatabase.makeInMemory()
        let saved = try database.save(account(hosts: ["unapproved.example.com"], allowsHTTP: false))
        #expect(!saved.allowsInsecureHTTP)
        #expect(saved.insecureHTTPHosts.isEmpty)
    }

    private func account(hosts: [String], allowsHTTP: Bool) -> Account {
        Account(
            serverId: "server-1",
            serverName: "Music",
            userId: "user-1",
            userName: "Listener",
            addresses: [URL(string: "https://music.example.com")!],
            allowsInsecureHTTP: allowsHTTP,
            insecureHTTPHosts: hosts,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }
}
