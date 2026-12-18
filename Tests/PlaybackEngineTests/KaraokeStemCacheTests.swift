import AVFAudio
import Testing

@testable import PlaybackEngine

struct KaraokeStemCacheTests {
    private func stems(at offset: Int, count: Int) throws -> KaraokeStemBuffers {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let buffers = try (0..<4).map { _ in
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            return buffer
        }
        return KaraokeStemBuffers(offset: offset, buffers: buffers)
    }

    @Test func aRunChainsSegmentsThatMeetEndToStart() throws {
        var cache = KaraokeStemCache()
        cache.add(try stems(at: 100, count: 100))
        cache.add(try stems(at: 0, count: 100))
        cache.add(try stems(at: 200, count: 50))

        let run = try #require(cache.run(from: 150))
        #expect(run.segments.map(\.offset) == [100, 200])
        #expect(run.through == 250)
        #expect(cache.run(from: 250) == nil)
    }

    @Test func overlappingSegmentsFromAnotherSeekAreSkipped() throws {
        var cache = KaraokeStemCache()
        cache.add(try stems(at: 0, count: 100))
        cache.add(try stems(at: 60, count: 100))
        cache.add(try stems(at: 100, count: 100))

        let run = try #require(cache.run(from: 10))
        #expect(run.segments.map(\.offset) == [0, 100])
        #expect(run.through == 200)
    }

    /// A seek starts its song's frames at zero: the cache keeps frames from the song's start, and each timeline moves
    /// them, so stems from one seek never play at another seek's positions (overlapping parts were heard).
    @Test func stemsMoveBetweenSeekTimelines() throws {
        var cache = KaraokeStemCache()
        let seekBase = 1_000
        cache.add(try stems(at: 0, count: 100).moved(by: seekBase))

        let run = try #require(cache.run(from: seekBase + 50))
        let moved = run.segments.map { $0.moved(by: -2_000) }
        #expect(moved.map(\.offset) == [-1_000])
        #expect(run.through == 1_100)
    }
}
