import Foundation
import Testing

@testable import Persistence

struct AppDatabaseFileTests {
    /// iOS keeps the database under "Application Support"; the space must not end up percent-encoded
    /// in the path SQLite opens, or nothing persists between launches.
    @Test func persistsUnderAFolderWithASpace() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "Application Support \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try AppDatabase.makeShared(in: root)
        try first.setSetting("kept", forKey: "persistence-check")

        let file = root.appending(path: "Database/songbird.sqlite")
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))

        let reopened = try AppDatabase.makeShared(in: root)
        #expect(try reopened.setting(String.self, forKey: "persistence-check") == "kept")
    }

    /// The app, its downloads and its song facts open the file at the same moment on the first launch.
    @Test func openingItSeveralTimesAtOnceCreatesItOnce() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "Songbird \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<6 {
                group.addTask {
                    let database = try AppDatabase.makeShared(in: root)
                    try database.migrateDownloads()
                    try database.setSetting(index, forKey: "opened-\(index)")
                }
            }
            try await group.waitForAll()
        }
    }
}
