import AVFAudio
import Foundation
import Testing

@testable import PlaybackEngine

/// An original started part way through, or seeked past what's downloaded, still ends up whole on the
/// phone: the skipped bytes download once the rest has, and a seek into them goes first.
@Suite(.patientLimit)
struct StreamGapFillTests {
    @Test func anOriginalOpenedPartWayFillsItsStartAndHandsOverTheWholeFile() async throws {
        let data = try StreamDecoderTests.referenceFLAC()
        let path = "/Audio/gap-\(UUID().uuidString)/stream"
        // The request from the start stalls after the header, as on a slow connection.
        let url = RangeServer.register(data, path: path, stallAfter: 48 * 1024)
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let completion = CompletionRecorder()
        // A jump distance smaller than this short file, so the seek below fetches its own range.
        let cache = try StreamCache.withCompletion({ completion.record($0) }) {
            try StreamCache(
                url: url, directory: directory, configuration: RangeServer.configuration, jumpDistance: 16 * 1024)
        }
        defer { cache.cancel() }
        cache.start()

        // A restored queue resumes the song four seconds in.
        let source = try await Task.detached {
            let source = try SeekableFileSource(cache: cache, container: "flac")
            try source.seek(to: 176_400)
            _ = try #require(try source.read(maxFrames: 512))
            return source
        }.value

        // Once the rest has downloaded, the start fills in and the whole file goes to the song cache.
        #expect(await completion.first() == data)
        #expect(completion.count == 1)
        let ranges = RangeServer.requestedRanges(path)
        let firstFill = try #require(ranges.firstIndex { !$0.hasSuffix("-") })
        #expect(ranges.first == "bytes=0-")
        #expect(ranges[1..<firstFill].contains { $0.hasSuffix("-") }, "the seek's range comes first: \(ranges)")
        #expect(cache.loadedFractions.ranges == [0...1])
        #expect(cache.loadedFractions.isComplete)
        // The stalled download from the start was cancelled for the seek's, and none is left open.
        #expect(RangeServer.cancellations(path) >= 1)
        #expect(await waitForReconnectEvent { RangeServer.openConnections(path) == 0 })

        // Scrolling back to the start plays from the phone.
        let samples = try await Task.detached {
            try source.seek(to: 0)
            let buffer = try #require(try source.read(maxFrames: 512))
            return (0..<2).map { Array(UnsafeBufferPointer(start: buffer.floatChannelData![$0], count: 64)) }
        }.value
        for channel in 0..<2 {
            let worst =
                samples[channel].indices.map {
                    abs(samples[channel][$0] - StreamDecoderTests.tone(frame: $0, channel: channel))
                }.max() ?? 1
            #expect(worst < 1e-3, "channel \(channel) does not start at the song's start: \(worst)")
        }
        #expect(RangeServer.requestedRanges(path) == ranges)
    }

    @Test func aSeekIntoAGapIsFetchedBeforeTheFillAndTheLoadedRangesGrowToTheWholeFile() async throws {
        let body = Data((0..<(300 * 1024)).map { UInt8(truncatingIfNeeded: ($0 &* 29) ^ ($0 >> 7)) })
        let path = "/gap-\(UUID().uuidString)"
        // No song cache here: the skipped bytes still download for playback.
        let url = RangeServer.register(body, path: path, stallAfter: 1024, holdsFills: true)
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = try StreamCache(
            url: url, directory: directory, configuration: RangeServer.configuration, jumpDistance: 4096)
        defer { cache.cancel() }
        cache.start()
        try #require(await waitForReconnectEvent { cache.downloadedCount == 1024 })

        // Playback starts at 200 KB; once that range reaches the end, the gap before it is asked for.
        #expect(try await read(cache, at: 200 * 1024) == body.subdata(in: (200 * 1024)..<(201 * 1024)))
        try #require(await waitForReconnectEvent { RangeServer.heldFillCount(path) == 1 })
        #expect(cache.loadedFractions.ranges == [0...(1024.0 / 307_200), (2.0 / 3)...1])

        // A seek into the gap fetches its own range at once instead of waiting behind the fill.
        #expect(try await read(cache, at: 100 * 1024) == body.subdata(in: (100 * 1024)..<(101 * 1024)))
        // When that range runs into the bytes already here, the rest of the gap is asked for instead.
        try #require(await waitForReconnectEvent { RangeServer.heldFillCount(path) == 2 })
        #expect(
            RangeServer.requestedRanges(path) == [
                "bytes=0-", "bytes=204800-", "bytes=1024-204799", "bytes=102400-", "bytes=1024-102399",
            ])
        #expect(cache.loadedFractions.ranges == [0...(1024.0 / 307_200), (1.0 / 3)...1])
        #expect(!cache.loadedFractions.isComplete)

        RangeServer.releaseFills(path)
        try #require(await waitForReconnectEvent { cache.isCached(0..<Int64(body.count)) })
        #expect(cache.loadedFractions.ranges == [0...1])
        #expect(cache.loadedFractions.isComplete)
        #expect(try await read(cache, at: 50 * 1024) == body.subdata(in: (50 * 1024)..<(51 * 1024)))
        #expect(RangeServer.requestedRanges(path).count == 5)
    }

    @Test func aGapThatKeepsFailingNeverFailsWhatsAlreadyHere() async throws {
        let body = Data((0..<(300 * 1024)).map { UInt8(truncatingIfNeeded: ($0 &* 17) ^ ($0 >> 5)) })
        let path = "/gap-failing-\(UUID().uuidString)"
        // More dropped fills than the three reconnects a waiting reader gets, as in a dead zone.
        let url = RangeServer.register(body, path: path, stallAfter: 1024, failsFills: 5)
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = try StreamCache(
            url: url, directory: directory, configuration: RangeServer.configuration, jumpDistance: 4096,
            reconnectPolicy: StreamReconnectPolicy(delays: [0.01, 0.02, 0.04])
        )
        defer { cache.cancel() }
        cache.start()
        try #require(await waitForReconnectEvent { cache.downloadedCount == 1024 })
        #expect(try await read(cache, at: 200 * 1024) == body.subdata(in: (200 * 1024)..<(201 * 1024)))

        try #require(await waitForReconnectEvent { cache.isCached(0..<Int64(body.count)) })
        #expect(RangeServer.requestedRanges(path).filter { $0 == "bytes=1024-204799" }.count == 6)
        #expect(try await read(cache, at: 250 * 1024) == body.subdata(in: (250 * 1024)..<(251 * 1024)))
    }

    @Test func gapsAreTheMissingBytesAfterAnOffsetThenFromTheStart() {
        var ranges = ByteRanges()
        ranges.insert(0..<100)
        ranges.insert(200..<300)
        #expect(ranges.firstGap(after: 300, length: 400) == 300..<400)
        #expect(ranges.firstGap(after: 150, length: 400) == 150..<200)
        #expect(ranges.firstGap(after: 0, length: 400) == 100..<200)
        ranges.insert(300..<400)
        #expect(ranges.firstGap(after: 400, length: 400) == 100..<200)
        ranges.insert(100..<200)
        #expect(ranges.firstGap(after: 0, length: 400) == nil)
    }

    private func read(_ cache: StreamCache, at offset: Int) async throws -> Data {
        try await Task.detached {
            var bytes = [UInt8](repeating: 0, count: 1024)
            let count = try bytes.withUnsafeMutableBytes {
                try cache.read(into: $0.baseAddress!, offset: Int64(offset), count: $0.count)
            }
            return Data(bytes.prefix(count))
        }.value
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Stream gaps \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
