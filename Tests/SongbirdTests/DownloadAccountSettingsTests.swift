import Foundation
import Persistence
import Testing

@testable import Player

@Suite(.patientLimit)
struct DownloadAccountSettingsTests {
    @Test func migratesGlobalDownloadPreferencesOnceForEachAccount() async throws {
        let database = try AppDatabase.makeInMemory()
        let directory = FileManager.default.temporaryDirectory.appending(path: "download-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var legacy = DownloadSettings()
        legacy.quality = .high
        legacy.allowsCellular = true
        try database.setSetting(legacy, forKey: "downloads")
        let engine = DownloadEngine(
            directory: directory, database: { database }, transport: SettingsDownloadTransport())
        let snapshots = SettingsDownloadSnapshots()
        await engine.observe { await snapshots.append($0) }
        let firstId = UUID()
        let secondId = UUID()
        await engine.activate(accountId: firstId, connection: nil)
        #expect(await snapshots.latest?.settings == legacy)
        #expect(try database.setting(DownloadSettings.self, forKey: "downloads.\(firstId.uuidString)") == legacy)
        var first = legacy
        first.quality = .normal
        first.offlineMode = true
        await engine.update(settings: first, for: firstId)
        await engine.activate(accountId: secondId, connection: nil)
        #expect(await snapshots.latest?.settings == legacy)
        var second = legacy
        second.allowsCellular = false
        await engine.update(settings: second, for: secondId)
        await engine.activate(accountId: firstId, connection: nil)
        #expect(await snapshots.latest?.settings == first)
        await engine.activate(accountId: secondId, connection: nil)
        #expect(await snapshots.latest?.settings == second)
        #expect(try database.setting(DownloadSettings.self, forKey: "downloads") == legacy)
    }
}

private actor SettingsDownloadSnapshots {
    var latest: DownloadSnapshot?
    func append(_ snapshot: DownloadSnapshot) { latest = snapshot }
}

private actor SettingsDownloadTransport: DownloadTransport {
    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {}
    func restore() async -> [DownloadTaskID] { [] }
    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {}
    func cancel(_ id: DownloadTaskID) async -> Data? { nil }
    func setSuspended(_ suspended: Bool) async {}
}
