import Foundation
import Testing

@testable import Casting

struct CastFileCRLCacheTests {
    @Test func publicBundleRoundTripsInApplicationSupportFolderWithSpaces() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Cast cache \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Application Support/revocations.json")
        let cache = CastFileCRLCache(fileURL: url)
        let bundle = Data([1, 2, 3, 4])
        cache.store(bundle, issuedAt: Date(timeIntervalSince1970: 100))
        #expect(cache.load() == bundle)
        #expect(CastFileCRLCache(fileURL: url).load() == bundle)
    }

    @Test func corruptFileReadsAsEmptyAndCanBeReplaced() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Cast cache \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("revocations.json")
        try Data("corrupt".utf8).write(to: url)
        let cache = CastFileCRLCache(fileURL: url)
        #expect(cache.load() == nil)
        cache.store(Data([9]), issuedAt: Date(timeIntervalSince1970: 200))
        #expect(CastFileCRLCache(fileURL: url).load() == Data([9]))
    }

    @Test func olderOrEqualIssuanceNeverReplacesNewerBundle() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Cast cache \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("revocations.json")
        let cache = CastFileCRLCache(fileURL: url)
        let newest = Data([3])
        cache.store(newest, issuedAt: Date(timeIntervalSince1970: 300))
        let reloaded = CastFileCRLCache(fileURL: url)
        reloaded.store(Data([1]), issuedAt: Date(timeIntervalSince1970: 100))
        reloaded.store(Data([2]), issuedAt: Date(timeIntervalSince1970: 300))
        #expect(reloaded.load() == newest)
        #expect(CastFileCRLCache(fileURL: url).load() == newest)
    }
}
