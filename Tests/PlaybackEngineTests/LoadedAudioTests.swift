import Foundation
import Testing

@testable import PlaybackEngine

struct LoadedAudioTests {
    @Test func theDecodedStretchAfterThePlayheadCountsAsLoaded() {
        let loaded = LoadedAudio(ranges: [36.5...120], startsAtDecoder: true)
        #expect(loaded.ranges(fromPlayheadAt: 31) == [31...120])
    }

    @Test func aDecoderThatCaughtUpWithTheDownloadStillShowsWhatsQueued() {
        let loaded = LoadedAudio(ranges: [40...40], startsAtDecoder: true)
        #expect(loaded.ranges(fromPlayheadAt: 33) == [33...40])
    }

    @Test func aKeptDownloadShowsItsRealGaps() {
        let loaded = LoadedAudio(ranges: [0...20, 36.5...120])
        #expect(loaded.ranges(fromPlayheadAt: 31) == [0...20, 36.5...120])
    }

    @Test func aPlayheadInsideTheFirstRangeChangesNothing() {
        let loaded = LoadedAudio(ranges: [30...120], startsAtDecoder: true)
        #expect(loaded.ranges(fromPlayheadAt: 45) == [30...120])
    }
}
