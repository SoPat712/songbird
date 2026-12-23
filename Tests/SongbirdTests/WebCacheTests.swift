import Foundation
import Testing

@testable import SongbirdModels

struct WebCacheTests {
    @Test func answersAreKeptInMemoryOnly() {
        let cache = WebCache.makeCache()
        #expect(cache.diskCapacity == 0)
        #expect(cache.memoryCapacity > 0)
    }

    @Test func savedAnswersGoAndOtherCachesStay() throws {
        let folder = URL.temporaryDirectory
            .appending(path: "web-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        let bodies = folder.appending(path: "fsCachedData", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bodies, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData/answer", "shaders.data"] {
            try Data("saved".utf8).write(to: folder.appending(path: name))
        }

        WebCache.removeSavedAnswers(in: folder)

        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(left == ["shaders.data"])
    }

    @Test func aFolderThatWasNeverThereIsFine() {
        WebCache.removeSavedAnswers(in: URL.temporaryDirectory.appending(path: "web-cache-missing"))
    }
}
