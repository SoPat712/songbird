import DesignSystem
import Foundation
import SongbirdModels
import SwiftUI

private enum HomePreviewData {
    static let now = Date(timeIntervalSince1970: 1_793_635_200)
    static let tracks = [
        PlayableTrack(
            id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 252,
            artworkURL: SampleCovers.url("Two Moons Over Ohio")),
        PlayableTrack(
            id: "northern-lights", title: "Northern Lights", artist: "Ada Mirren", duration: 211,
            artworkURL: SampleCovers.url("Northern Lights")),
        PlayableTrack(
            id: "ember-season", title: "Ember Season", artist: "The Lantern Choir", duration: 224,
            artworkURL: SampleCovers.url("Ember Season")),
        PlayableTrack(
            id: "slow-weather", title: "Slow Weather", artist: "Marlowe Kane", duration: 177,
            artworkURL: SampleCovers.url("Slow Weather")),
    ]
    static let storedMixes: [HomeStoredMix] = [
        storedMix(
            "heavy-rotation", name: "Heavy Rotation", reason: "Your most played, last 30 days", state: .ready, count: 50
        ),
        storedMix("long-lost", name: "Long Lost", reason: "Not played since May", state: .ready, count: 38),
        storedMix("building", name: "On the Horizon", reason: "A fresh mix for you", state: .building, count: 0),
        storedMix("listening", name: "Deep Cuts", reason: "More from your favorites", state: .needsListening, count: 0),
        storedMix("empty", name: "New Discoveries", reason: "Something new to hear", state: .empty, count: 0),
    ]
    static let releases: [AllstarrRelease] = [
        AllstarrRelease(
            id: "halcyon", title: "Halcyon Days", kind: "album", date: "2026-11-02",
            artist: .init(artistId: "marlowe", name: "Marlowe Kane"), albumId: "halcyon",
            coverURL: SampleCovers.url("Halcyon Days")),
        AllstarrRelease(
            id: "night-drive", title: "Night Drive", kind: "single", date: "2026-11-01",
            artist: .init(artistId: "paper-harbor", name: "Paper Harbor"), albumId: "night-drive",
            coverURL: SampleCovers.url("Night Drive")),
        AllstarrRelease(
            id: "paper-moons", title: "Paper Moons", kind: "album", date: "2026-10-30",
            artist: .init(artistId: "juno", name: "Juno Reyes"), albumId: "paper-moons",
            coverURL: SampleCovers.url("Paper Moons")),
        AllstarrRelease(
            id: "northern-lights", title: "Northern Lights", kind: "single", date: "2026-10-28",
            artist: .init(artistId: "ada", name: "Ada Mirren"), albumId: "northern-lights",
            coverURL: SampleCovers.url("Northern Lights")),
    ]

    private static func storedMix(
        _ id: String, name: String, reason: String, state: AllstarrMix.State, count: Int
    ) -> HomeStoredMix {
        HomeStoredMix(
            summary: AllstarrMix(
                id: id, kind: id, name: name, description: reason, state: state, itemCount: count,
                duration: Double(count) * 230.4, updatedAt: now.addingTimeInterval(-3_600),
                coverURL: nil, inApps: true, playlistId: nil
            ),
            coverURLs: []
        )
    }
    static let feed = HomeFeed(
        madeForYou: [
            Mix(
                id: "heavy-rotation",
                title: "Heavy Rotation",
                reason: "Your most played, last 30 days",
                tracks: (0..<50).map { index in
                    PlayableTrack(
                        id: "rotation-\(index)", title: tracks[index % tracks.count].title,
                        artist: tracks[index % tracks.count].artist, duration: 230.4,
                        artworkURL: tracks[index % tracks.count].artworkURL)
                },
                coverURLs: []
            ),
            Mix(
                id: "long-lost",
                title: "Long Lost",
                reason: "Not played since May",
                tracks: (0..<38).map { index in
                    PlayableTrack(
                        id: "lost-\(index)", title: tracks[index % tracks.count].title,
                        artist: tracks[index % tracks.count].artist, duration: 231,
                        artworkURL: tracks[index % tracks.count].artworkURL)
                },
                coverURLs: []
            ),
        ],
        jumpBackIn: [
            .album(
                AlbumSummary(
                    id: "halcyon-days", title: "Halcyon Days", artist: "Marlowe Kane",
                    artworkURL: SampleCovers.url("Halcyon Days")),
                playedAt: now.addingTimeInterval(-7_200)),
            .album(
                AlbumSummary(
                    id: "ember-season", title: "Ember Season", artist: "The Lantern Choir",
                    artworkURL: SampleCovers.url("Ember Season")),
                playedAt: now.addingTimeInterval(-86_400)),
            .playlist(
                PlaylistSummary(
                    id: "night-drives", name: "Night Drives", songCount: 32, duration: 7_200,
                    artworkURL: SampleCovers.url("Night Drives")),
                playedAt: now.addingTimeInterval(-90_000)),
            .album(
                AlbumSummary(
                    id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes",
                    artworkURL: SampleCovers.url("Paper Moons")),
                playedAt: now.addingTimeInterval(-172_800)),
            .album(
                AlbumSummary(
                    id: "low-tide-songs", title: "Low Tide Songs", artist: "Paper Harbor",
                    artworkURL: SampleCovers.url("Low Tide Songs")),
                playedAt: now.addingTimeInterval(-604_000)),
            .artist(
                ArtistSummary(
                    id: "faint-machinery", name: "Faint Machinery", artworkURL: SampleCovers.url("Faint Machinery")),
                playedAt: now.addingTimeInterval(-200_000)),
        ],
        recentlyPlayed: tracks.enumerated().map { index, track in
            RecentPlay(
                song: LibraryTrack(track: track, isExplicit: index == 0),
                playedAt: now.addingTimeInterval(-[0.0, 840, 3_600, 7_200][index])
            )
        }
    )
}

#if DEBUG
/// `fixture-home` and `fixture-made-for-you`: Home with allstarr's mixes, and the Made for you list, with made-up
/// mixes and no server.
struct HomeFixtureScreen: View {
    let showsMadeForYouList: Bool
    /// The app's own mixes, as on plain Jellyfin, instead of allstarr's.
    var showsPlainMixes = false

    var body: some View {
        if showsMadeForYouList {
            NavigationStack {
                MadeForYouContent(
                    storedMixes: showsPlainMixes ? [] : HomePreviewData.storedMixes,
                    mixes: showsPlainMixes ? HomePreviewData.feed.madeForYou : []
                )
            }
            .environment(\.locale, Locale(identifier: "en_US"))
            .preferredColorScheme(.dark)
        } else {
            HomePreview(showsAllstarr: true)
                .preferredColorScheme(.dark)
        }
    }
}
#endif

private struct HomePreview: View {
    var feed: HomeFeed? = HomePreviewData.feed
    var isLoading = false
    var hasError = false
    var showsAllstarr = false

    var body: some View {
        NavigationStack {
            HomeContent(
                feed: feed,
                isLoading: isLoading,
                hasError: hasError,
                now: HomePreviewData.now,
                refresh: {},
                playMix: { _ in },
                playSong: { _ in },
                showsSongContextMenus: false,
                storedMixes: showsAllstarr ? HomePreviewData.storedMixes : nil,
                releases: showsAllstarr ? HomePreviewData.releases : [],
                followedArtistCount: showsAllstarr ? 12 : 0
            )
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    InitialAvatar(name: "Sam", size: 32)
                }
            }
        }
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
    }
}

#Preview("Home · Light") {
    HomePreview()
        .preferredColorScheme(.light)
}

#Preview("Home · Landscape", traits: .fixedLayout(width: 844, height: 390)) {
    HomePreview()
        .environment(\.verticalSizeClass, .compact)
        .preferredColorScheme(.dark)
}

#Preview("Home · Dark") {
    HomePreview()
        .preferredColorScheme(.dark)
}

#Preview("Home · Accessibility") {
    HomePreview()
        .dynamicTypeSize(.accessibility5)
        .preferredColorScheme(.dark)
}

#Preview("Home · Loading") {
    HomePreview(feed: nil, isLoading: true)
}

#Preview("Home · Empty") {
    HomePreview(feed: HomeFeed(madeForYou: [], jumpBackIn: [], recentlyPlayed: []))
}

#Preview("Home · Error") {
    HomePreview(feed: nil, hasError: true)
}

#Preview("Home · Error · Accessibility") {
    HomePreview(feed: nil, hasError: true)
        .dynamicTypeSize(.accessibility5)
}

#Preview("Home · Stored mixes and releases · Light") {
    HomePreview(showsAllstarr: true)
        .preferredColorScheme(.light)
}

#Preview("Home · Stored mixes and releases · Dark") {
    HomePreview(showsAllstarr: true)
        .preferredColorScheme(.dark)
}

#Preview("Home · Stored mixes and releases · Accessibility") {
    HomePreview(showsAllstarr: true)
        .dynamicTypeSize(.accessibility5)
        .preferredColorScheme(.dark)
}

#Preview("Home · iPad") {
    HomePreview(showsAllstarr: true)
        .measuresWidePage()
        .environment(\.usesTabletLayout, true)
        .frame(width: 870, height: 834)
}

#Preview("Home · iPad · Accessibility") {
    HomePreview(showsAllstarr: true)
        .measuresWidePage()
        .environment(\.usesTabletLayout, true)
        .dynamicTypeSize(.accessibility3)
        .frame(width: 700, height: 834)
}
