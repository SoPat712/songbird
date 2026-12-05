import AllstarrAPI
import SongbirdModels
import Foundation
import LyricsKit
@testable import ServerKit
import Testing

struct LyricSearchSyncTests {
    private let lyrics = Lyrics(timing: .line, lines: [
        LyricLine(id: 0, start: 20, end: 30, text: "Floating above the clouds"),
    ])

    @Test func unsyncedLineWithoutServerStartSkipsLookup() {
        let hit = hit(synced: false)

        #expect(!LyricSearchLine.needsLookup(for: hit))
        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == nil)
    }

    @Test(arguments: [nil, true] as [Bool?])
    func unknownOrSyncedLinePermitsLookup(synced: Bool?) {
        let hit = hit(synced: synced)

        #expect(LyricSearchLine.needsLookup(for: hit))
        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == 20_000)
    }

    @Test(arguments: [nil, false, true] as [Bool?])
    func serverStartWinsWithoutLookup(synced: Bool?) {
        let hit = hit(synced: synced, startMs: 12_345)

        #expect(!LyricSearchLine.needsLookup(for: hit))
        #expect(LyricSearchLine.startMs(for: hit, in: lyrics) == 12_345)
        #expect(LyricSearchLine.startMs(for: hit, in: nil) == 12_345)
    }

    @Test(arguments: [nil, false, true] as [Bool?])
    func mappingPreservesOptionalSyncState(synced: Bool?) async {
        let service = AllstarrService(
            connection: JellyfinConnection(
                baseURL: URL(string: "https://music.example")!, authorization: "test",
                deviceId: "device", userId: "listener", isAllstarr: true
            ),
            capabilities: nil
        )
        let value = Components.Schemas.LyricsSearchResult(
            itemId: "song", title: "Song", artist: "Artist", isExternal: false,
            line: .init(text: "Floating above the clouds", synced: synced),
            highlights: [], score: 1, source: .init(id: "stored", name: "Stored lyrics")
        )

        let mapped = await service.searchHit(value)

        #expect(mapped.synced == synced)
    }

    private func hit(synced: Bool?, startMs: Int64? = nil) -> LyricSearchHit {
        LyricSearchHit(
            itemId: "song", title: "Song", artist: "Artist", album: nil, albumId: nil, isExternal: false,
            text: "Floating above the clouds", startMs: startMs, endMs: nil, before: nil, after: nil,
            synced: synced, highlights: [], score: 1, source: .init(id: "stored", name: "Stored lyrics")
        )
    }
}
