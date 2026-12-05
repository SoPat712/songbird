import AllstarrAPI
import SongbirdModels
import Foundation
@testable import ServerKit
import Testing

struct MixArtworkSourceTests {
    @Test func renderedCoverWinsAndRetainsItsVersion() {
        let cover = URL(string: "https://music.example/jellyfin/allstarr/v1/mixes/rotation/cover?v=2")!
        let songs = artworkURLs
        let summary = mix(coverURL: cover, artworkURLs: songs)

        #expect(summary.artworkSource() == .cover(cover))
        #expect(summary.artworkSource(coverFailed: true) == .mosaic(songs))
        var refreshed = summary
        refreshed.coverURL = URL(string: "https://music.example/jellyfin/allstarr/v1/mixes/rotation/cover?v=3")!
        #expect(refreshed.artworkSource() != summary.artworkSource())
    }

    @Test func listedArtworkWinsBeforeLoadingItems() {
        #expect(mix(artworkURLs: artworkURLs).artworkSource() == .mosaic(artworkURLs))
    }

    @Test func listedArtworkKeepsFourDistinctCoversInOrder() {
        let songs = artworkURLs
        let extra = URL(string: "https://music.example/Items/extra/Images/Primary")!
        let repeated = [songs[0], songs[0], songs[1], songs[2], songs[3], extra]

        #expect(mix(artworkURLs: repeated).artworkSource() == .mosaic(songs))
    }

    @Test func absentOrEmptyListedArtworkLoadsItems() {
        #expect(mix().artworkSource() == .items)
        #expect(mix(artworkURLs: []).artworkSource() == .items)
        let cover = URL(string: "https://music.example/allstarr/v1/mixes/rotation/cover?v=2")!
        #expect(mix(coverURL: cover).artworkSource(coverFailed: true) == .items)
    }

    @Test func mappingResolvesVersionedCoverAndListedArtworkOnTheListenerMount() async throws {
        let json = #"""
        {
          "mixId":"rotation", "kind":"on-repeat", "name":"Heavy Rotation", "description":"Your most played",
          "state":"ready", "itemCount":50, "durationMs":11520000, "inApps":true,
          "coverUrl":"/allstarr/v1/mixes/rotation/cover?v=ced9a98e%2F2&size=600",
          "artworkUrls":["/allstarr/v1/images/song?version=7", "Items/album/Images/Primary", "https://other.example/cover"]
        }
        """#
        let value = try JSONDecoder().decode(Components.Schemas.ClientMix.self, from: Data(json.utf8))
        let summary = await service.mixFacts(value)

        #expect(summary.coverURL?.absoluteString
            == "https://music.example/jellyfin/allstarr/v1/mixes/rotation/cover?v=ced9a98e%2F2&size=600")
        #expect(summary.artworkURLs?.map(\.absoluteString) == [
            "https://music.example/jellyfin/allstarr/v1/images/song?version=7",
            "https://music.example/jellyfin/Items/album/Images/Primary",
        ])
    }

    @Test(arguments: ["", #", "artworkUrls":null"#, #", "artworkUrls":[]"#])
    func olderMixSummariesDecodeWithoutListedArtwork(artworkField: String) async throws {
        let json = #"""
        {"mixId":"rotation", "kind":"on-repeat", "name":"Heavy Rotation", "description":"Your most played",
         "state":"ready", "itemCount":50, "durationMs":11520000, "inApps":true, "coverUrl":""\#(artworkField)}
        """#
        let value = try JSONDecoder().decode(Components.Schemas.ClientMix.self, from: Data(json.utf8))
        let summary = await service.mixFacts(value)

        #expect((summary.artworkURLs ?? []).isEmpty)
        #expect(summary.artworkSource() == .items)
        #expect(summary.section == nil)
        #expect(summary.source == nil)
        #expect(summary.sourcePlaylistId == nil)
    }

    @Test func serviceFeedMappingKeepsItsSectionAndSourceIdentifiers() async throws {
        let value = Components.Schemas.ClientMix(
            mixId: "spotify-chart", kind: "external", name: "Top 50", description: "",
            state: .ready, itemCount: 50, durationMs: 0, coverUrl: "", inApps: false,
            section: "yourServices", source: "spotify", sourcePlaylistId: "chart-50"
        )
        let summary = await service.mixFacts(value)

        #expect(summary.section == "yourServices")
        #expect(summary.source == "spotify")
        #expect(summary.sourcePlaylistId == "chart-50")
        #expect(summary.state == .ready)
        #expect(summary.itemCount == 50)
        #expect(summary.duration == 0)
    }

    private var artworkURLs: [URL] {
        (1...4).map { URL(string: "https://music.example/Items/album-\($0)/Images/Primary")! }
    }

    private func mix(coverURL: URL? = nil, artworkURLs: [URL]? = nil) -> AllstarrMix {
        AllstarrMix(
            id: "rotation", kind: "on-repeat", name: "Heavy Rotation", description: "Your most played",
            state: .ready, itemCount: 50, duration: 11_520, updatedAt: nil,
            coverURL: coverURL, inApps: true, playlistId: nil, artworkURLs: artworkURLs
        )
    }

    private var service: AllstarrService {
        AllstarrService(connection: JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "listener",
            deviceId: "device", userId: "listener", isAllstarr: true
        ), capabilities: nil)
    }
}
