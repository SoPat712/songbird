import Foundation
import LyricsKit
import SongbirdModels
import Testing

@testable import ServerKit

struct LyricsCacheTests {
    @Test func retainsTwelveRecentSongsAndReadsRenewRecency() throws {
        var cache = LyricsMemoryCache()
        let lyrics = LyricsParser.lrc("[00:01]A line")
        for index in 0..<12 { cache.store(lyrics, for: key("song-\(index)")) }
        #expect(cache.entry(for: key("song-0"))?.lyrics == lyrics)

        cache.store(lyrics, for: key("song-12"))

        #expect(cache.entry(for: key("song-1")) == nil)
        #expect(cache.entry(for: key("song-0"))?.lyrics == lyrics)
        for index in 2...12 {
            let cachedLookup = cache.entry(for: key("song-\(index)"))
            let cached = try #require(cachedLookup)
            #expect(cached.lyrics == lyrics)
        }
    }

    @Test func keepsStaleLyricsForDisplayAndRefreshesOnlyAfterTenMinutes() throws {
        var cache = LyricsMemoryCache()
        let now = ContinuousClock.now
        let lyrics = LyricsParser.lrc("Cached text")
        cache.store(lyrics, for: key("song"), at: now)
        let entryLookup = cache.entry(for: key("song"))
        let entry = try #require(entryLookup)

        #expect(!entry.needsRefresh(at: now.advanced(by: .seconds(599))))
        #expect(!entry.needsRefresh(at: now.advanced(by: .seconds(600))))
        #expect(entry.needsRefresh(at: now.advanced(by: .seconds(601))))
        #expect(entry.lyrics == lyrics)
    }

    @Test func distinguishesMissingLyricsFromAnUnrequestedSong() throws {
        var cache = LyricsMemoryCache()
        cache.store(nil, for: key("instrumental"))

        let instrumentalLookup = cache.entry(for: key("instrumental"))
        let instrumental = try #require(instrumentalLookup)
        #expect(instrumental.lyrics == nil)
        #expect(cache.entry(for: key("unknown")) == nil)
    }

    @Test func routeAndEffectiveVersionHaveSeparateEntries() {
        var cache = LyricsMemoryCache()
        let plain = LyricsParser.lrc("Plain text")
        let rich = LyricsParser.lrc("[00:01]Rich text")
        let chosen = AllstarrLyricsChosen(sourceId: "library", layer: "personal")
        let plainKey = LyricsCacheKey(itemId: "song", allstarrRich: false, selection: nil)
        let richKey = key("song")
        let chosenKey = LyricsCacheKey(itemId: "song", allstarrRich: true, selection: chosen)
        cache.store(plain, for: plainKey)
        cache.store(rich, for: richKey)

        #expect(cache.entry(for: plainKey)?.lyrics == plain)
        #expect(cache.entry(for: richKey)?.lyrics == rich)
        #expect(cache.entry(for: chosenKey) == nil)
        cache.store(plain, for: chosenKey)
        #expect(cache.entry(for: chosenKey)?.lyrics == plain)
        #expect(cache.entry(for: richKey)?.lyrics == rich)
    }

    private func key(_ itemId: String) -> LyricsCacheKey {
        LyricsCacheKey(itemId: itemId, allstarrRich: true, selection: nil)
    }
}
