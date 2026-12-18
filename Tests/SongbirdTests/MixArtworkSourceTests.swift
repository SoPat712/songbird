import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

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
}
