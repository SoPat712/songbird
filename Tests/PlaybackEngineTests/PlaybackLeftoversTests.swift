import Foundation
import Testing

@testable import PlaybackEngine

struct PlaybackLeftoversTests {
    @Test func onlyAudioLeftByAnEarlierLaunchIsRemoved() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "leftovers \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func add(_ name: String) throws { try Data([1]).write(to: directory.appending(path: name)) }
        for name in ["stream-1.cache", "transcode-2.mp3", "prefetch-3.flac", "cover.jpg"] { try add(name) }

        let removal = PlaybackLeftovers.remove(in: directory)
        try add("stream-4.cache")
        await removal.value

        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        #expect(Set(left) == ["cover.jpg", "stream-4.cache"])
    }

    @Test func aFullDiskIsToldFromOtherWriteErrors() {
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let wrapped = NSError(
            domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [NSUnderlyingErrorKey: full])
        #expect(StreamCache.isStorageFull(full))
        #expect(StreamCache.isStorageFull(wrapped))
        #expect(StreamCache.isStorageFull(CocoaError(.fileWriteOutOfSpace)))
        #expect(!StreamCache.isStorageFull(CocoaError(.fileWriteNoPermission)))
    }
}
