import Foundation
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.patientLimit)
struct StreamCompletionTests {
    @Test func aFinishedStreamHandsOverItsWholeFileOnce() async throws {
        let body = Data((0..<(300 * 1024)).map { UInt8(truncatingIfNeeded: ($0 &* 7) ^ ($0 >> 9)) })
        let url = RangeServer.register(body, path: "/complete-\(UUID().uuidString)")
        let directory = FileManager.default.temporaryDirectory.appending(path: "stream completion \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let completion = CompletionRecorder()

        let cache = try StreamCache.withCompletion({ completion.record($0) }) {
            try StreamCache(url: url, directory: directory, configuration: RangeServer.configuration)
        }
        defer { cache.cancel() }
        cache.start()

        #expect(await completion.first() == body)
        #expect(cache.isCached(0..<Int64(body.count)))
        #expect(completion.count == 1)
    }

    @Test func reachingTheEndAfterASeekFillsTheSkippedBytesAndHandsOverTheWholeFile() async throws {
        let body = Data((0..<(300 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        // The first request stalls, so the seek below downloads from its own offset to the end first.
        let path = "/seeked-\(UUID().uuidString)"
        let url = RangeServer.register(body, path: path, stallAfter: 1024)
        let directory = FileManager.default.temporaryDirectory.appending(path: "stream completion \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let completion = CompletionRecorder()

        let cache = try StreamCache.withCompletion({ completion.record($0) }) {
            try StreamCache(
                url: url, directory: directory, configuration: RangeServer.configuration, jumpDistance: 4096)
        }
        defer { cache.cancel() }
        cache.start()
        try #require(await waitForReconnectEvent { cache.downloadedCount == 1024 })
        let offset = 200 * 1024
        let read = Task.detached {
            var bytes = [UInt8](repeating: 0, count: 1024)
            let count = try bytes.withUnsafeMutableBytes {
                try cache.read(into: $0.baseAddress!, offset: Int64(offset), count: $0.count)
            }
            return Data(bytes.prefix(count))
        }

        #expect(try await read.value == body.subdata(in: offset..<(offset + 1024)))
        #expect(await completion.first() == body)
        #expect(completion.count == 1)
        #expect(cache.isCached(0..<Int64(body.count)))
        // Only the skipped bytes, after the seek's own range.
        #expect(RangeServer.requestedRanges(path) == ["bytes=0-", "bytes=\(offset)-", "bytes=1024-\(offset - 1)"])
    }

    @Test func aFinishedTranscodeReportsWithoutAFile() async throws {
        let url = ChunkedServer.register(
            try ProgressiveDecoderTests.fixture(), path: "/Audio/\(UUID().uuidString)/stream.mp3")
        let completion = CompletionRecorder()

        let decoder = try StreamCache.withCompletion({ completion.record($0) }) {
            try ProgressiveDecoder(
                url: url, headers: [:], container: "mp3", startTime: 0,
                configuration: ChunkedServer.configuration, timeout: 5
            )
        }

        #expect(await completion.first() == nil)
        #expect(completion.count == 1)
        withExtendedLifetime(decoder) {}
    }
}

/// Copies each reported file while it's still valid and wakes the test without polling.
final class CompletionRecorder: Sendable {
    private struct State {
        var reports: [Data?] = []
        var files: [URL?] = []
        var waiters: [CheckedContinuation<Data?, Never>] = []
    }

    private let state = Mutex(State())

    var count: Int { state.withLock { $0.reports.count } }
    var files: [URL?] { state.withLock { $0.files } }

    func record(_ file: URL?) {
        let contents = file.flatMap { try? Data(contentsOf: $0) }
        let waiters = state.withLock { state in
            defer { state.waiters = [] }
            state.reports.append(contents)
            state.files.append(file)
            return state.waiters
        }
        for waiter in waiters { waiter.resume(returning: contents) }
    }

    func first() async -> Data? {
        await withCheckedContinuation { continuation in
            let reported = state.withLock { state -> Data?? in
                if let first = state.reports.first { return .some(first) }
                state.waiters.append(continuation)
                return nil
            }
            if let reported { continuation.resume(returning: reported) }
        }
    }
}
