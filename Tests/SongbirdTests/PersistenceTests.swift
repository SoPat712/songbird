import Foundation
import GRDB
import Persistence
import SongbirdModels
import Testing

struct AppDatabaseTests {
    let database: AppDatabase

    init() throws {
        database = try AppDatabase.makeInMemory()
    }

    private func account(user: String = "u1", addresses: [String]) -> Account {
        Account(
            serverId: "server-1",
            serverName: "Home",
            userId: user,
            userName: user.uppercased(),
            addresses: addresses.compactMap(URL.init(string:))
        )
    }

    @Test func savesAndReadsAccounts() throws {
        let saved = try database.save(account(addresses: ["http://192.168.1.20:8096"]))
        let all = try database.accounts()
        #expect(all.map(\.id) == [saved.id])
        #expect(all.first?.addresses.map(\.absoluteString) == ["http://192.168.1.20:8096"])
    }

    @Test func signingInAgainUpdatesTheSameAccountAndMergesAddresses() throws {
        let first = try database.save(account(addresses: ["http://192.168.1.20:8096"]))
        let second = try database.save(account(addresses: ["https://jfm.example.com"]))
        #expect(second.id == first.id)
        let all = try database.accounts()
        #expect(all.count == 1)
        #expect(all.first?.addresses.map(\.absoluteString) == ["https://jfm.example.com", "http://192.168.1.20:8096"])
    }

    @Test func differentUsersAreSeparateAccounts() throws {
        try database.save(account(user: "u1", addresses: ["https://jfm.example.com"]))
        try database.save(account(user: "u2", addresses: ["https://jfm.example.com"]))
        #expect(try database.accounts().count == 2)
    }

    @Test func currentAccountRoundTripsAndClears() throws {
        let saved = try database.save(account(addresses: ["https://jfm.example.com"]))
        try database.setCurrentAccountId(saved.id)
        #expect(try database.currentAccountId == saved.id)
        try database.setCurrentAccountId(nil)
        #expect(try database.currentAccountId == nil)
    }

    @Test func savingASettingAgainWritesOnlyWhatChanged() throws {
        let queue = try DatabaseQueue()
        let database = try AppDatabase(queue)
        func rowsWritten() throws -> Int {
            try queue.read { try Int.fetchOne($0, sql: "SELECT total_changes()") ?? 0 }
        }
        try database.setSetting("first", forKey: "example")
        let written = try rowsWritten()
        try database.setSetting("first", forKey: "example")
        #expect(try rowsWritten() == written)
        try database.setSetting("second", forKey: "example")
        #expect(try rowsWritten() == written + 1)
        #expect(try database.setting(String.self, forKey: "example") == "second")
    }

    @Test func deleteRemovesAccount() throws {
        let saved = try database.save(account(addresses: ["https://jfm.example.com"]))
        try database.delete(accountId: saved.id)
        #expect(try database.accounts().isEmpty)
    }
}

struct AllstarrCapabilitiesTests {
    @Test func decodesCapabilitiesAndTreatsUnknownFeaturesAsOff() throws {
        let json =
            #"{"serverVersion":"1.9.0","apiVersion":1,"features":{"titleMarkers":true,"mixes":false,"somethingNew":true}}"#
        let caps = try JSONDecoder().decode(AllstarrCapabilities.self, from: Data(json.utf8))
        #expect(caps.supports(.titleMarkers))
        #expect(!caps.supports(.mixes))
        #expect(!caps.supports(.lyricsSearch))
    }
}

struct PrivateAddressTests {
    @Test(arguments: [
        ("http://192.168.1.20:8096", true),
        ("http://10.0.0.5", true),
        ("http://172.16.4.1", true),
        ("http://jellyfin.local", true),
        ("https://jfm.example.com", false),
        ("http://8.8.8.8", false),
    ])
    func classifiesAddresses(address: String, isPrivate: Bool) throws {
        #expect(try #require(URL(string: address)).isPrivateNetworkAddress == isPrivate)
    }
}
