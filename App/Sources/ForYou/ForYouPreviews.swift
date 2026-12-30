import ServerKit
import SongbirdModels
import SwiftUI

#if DEBUG
enum ForYouPreviewData {
    static let now = Date(timeIntervalSince1970: 1_793_664_000)
    static let mixes: [ForYouStoredMix] = [
        mix("daily-1", kind: "daily-mix", name: "Daily Mix 1", detail: "Pierce Murphy, Josh Woodward and more"),
        mix("daily-2", kind: "daily-mix", name: "Daily Mix 2", detail: "Cloudkicker, Stellardrone and more"),
        mix("daily-3", kind: "daily-mix", name: "Daily Mix 3", detail: "Chris Zabriskie, oji and more"),
        mix("discover", kind: "discover-weekly", name: "Discover Weekly", detail: "Fresh finds for your week"),
        mix("radar", kind: "release-radar", name: "Release Radar", detail: "New music from your favorites"),
        mix("repeat", kind: "on-repeat", name: "On Repeat", detail: "The songs you keep coming back to"),
        mix(
            "rewind", kind: "rewind", name: "Rewind", detail: "Your favorites, revisited",
            state: unfinished(.needsListening)),
        mix("chill", kind: "chill", name: "Chill", detail: "Music for chill, updated Monday"),
        serviceFeed("orbit-chart", name: "Top 50", source: "orbit"),
        serviceFeed("loved", name: "Loved on Last.fm", source: "lastfm", inApps: true),
        serviceFeed("recommended", name: "Recommended for you", source: "listenbrainz"),
        mix("long-lost", kind: "rewind", name: "Long Lost", detail: "Not played since October 2025"),
        mix(
            "focus", kind: "focus", name: "Focus", detail: "Music for focus, updated Monday",
            state: unfinished(.building)),
    ]
    static let releases: [AllstarrRelease] = [
        AllstarrRelease(
            id: "quiet-music", title: "quiet music.", kind: "album", date: "2026-11-01",
            artist: .init(artistId: "oji", name: "oji"), albumId: "quiet-music",
            coverURL: SampleCovers.url("quiet music.")
        ),
        AllstarrRelease(
            id: "fellow-traveler", title: "Fellow Traveler", kind: "album", date: "2026-10-31",
            artist: .init(artistId: "pierce-murphy", name: "Pierce Murphy"), albumId: "fellow-traveler",
            coverURL: SampleCovers.url("Fellow Traveler")
        ),
        AllstarrRelease(
            id: "hengestesieg", title: "Hengestesieg", kind: "ep", date: "2026-10-24",
            artist: .init(artistId: "axletree", name: "Axletree"), albumId: "hengestesieg",
            coverURL: SampleCovers.url("Hengestesieg")
        ),
    ]
    static let unavailableMixes = [
        mix("daily-building", kind: "daily-mix", name: "Daily Mix 1", detail: "Made for your day", state: .building),
        mix("discover-empty", kind: "discover-weekly", name: "Discover Weekly", detail: "Fresh finds", state: .empty),
        mix("repeat-building", kind: "on-repeat", name: "On Repeat", detail: "Your favorites", state: .building),
        mix(
            "rewind-locked", kind: "rewind", name: "Rewind", detail: "Your favorites, revisited", state: .needsListening
        ),
    ]

    /// With covers the page stands for one in daily use, where every mix is ready.
    private static func unfinished(_ state: AllstarrMix.State) -> AllstarrMix.State {
        SampleCovers.areShown ? .ready : state
    }

    static func mix(
        _ id: String, kind: String, name: String, detail: String, state: AllstarrMix.State = .ready
    ) -> ForYouStoredMix {
        ForYouStoredMix(
            summary: AllstarrMix(
                id: id, kind: kind, name: name, description: detail, state: state,
                itemCount: state == .ready ? 30 : 0, duration: state == .ready ? 7_200 : 0,
                updatedAt: now, coverURL: nil, inApps: true, playlistId: nil
            ),
            coverURL: nil
        )
    }

    /// `-SongbirdDebugForYouSaved`: saves songs for two of the made-up mixes, the first with songs that are on the
    /// phone and the second with songs that aren't, to see For You offline on an account that has no mixes.
    @MainActor
    static func saveMixSongs(accountID: UUID?, store: SavedPageStore) async {
        let here = Array(OnPhoneLibrary.shared.tracks(accountID: accountID).prefix(12))
        let elsewhere = (1...8).map {
            PlayableTrack(
                id: "debug-away-\($0)", title: "Somewhere Else \($0)", artist: "Paper Harbor", album: "Salt & Static",
                duration: 200)
        }
        for (mix, tracks) in [(mixes[0], here), (mixes[1], elsewhere)] {
            await SavedMixes.keep(
                Mix(
                    id: mix.id, title: mix.summary.name, reason: mix.summary.description, tracks: tracks, coverURLs: []),
                accountID: accountID, store: store
            )
        }
    }

    static func serviceFeed(_ id: String, name: String, source: String, inApps: Bool = false) -> ForYouStoredMix {
        ForYouStoredMix(
            summary: AllstarrMix(
                id: id, kind: "external", name: name, description: "", state: .ready,
                itemCount: 0, duration: 0, updatedAt: now, coverURL: nil, inApps: inApps,
                playlistId: inApps ? "playlist-\(id)" : nil,
                section: "yourServices", source: source, sourcePlaylistId: "feed-\(id)"
            ),
            coverURL: nil
        )
    }
}

/// `fixture-for-you`: For You with made-up mixes and releases and no server.
struct ForYouFixtureScreen: View {
    var body: some View {
        // The services' marks come from a server, so a page shown with covers leaves their feeds out.
        ForYouPreview(mixes: ForYouPreviewData.mixes.filter { !SampleCovers.areShown || !$0.isFromYourServices })
    }
}

private struct ForYouPreview: View {
    var mixes = ForYouPreviewData.mixes
    var releases = ForYouPreviewData.releases
    var isLoading = false
    var hasError = false

    var body: some View {
        NavigationStack {
            ForYouContent(
                mixes: mixes, releases: releases, isLoading: isLoading,
                mixesFailed: hasError, releasesFailed: hasError,
                refresh: {}, openMix: { _ in }, openRelease: { _ in }, seeAllReleases: {}
            )
        }
    }
}

private struct ForYouReleasesPreview: View {
    var releases = ForYouPreviewData.releases
    var isLoading = false
    var hasError = false

    var body: some View {
        NavigationStack(path: .constant(["releases"])) {
            Text("For You")
                .navigationTitle("For You")
                .hiddenNavigationTitle()
                .navigationDestination(for: String.self) { _ in
                    ForYouReleasesContent(
                        releases: releases, followedArtistCount: 12,
                        isLoading: isLoading, hasError: hasError, now: ForYouPreviewData.now,
                        open: { _ in }, play: { _ in }, showFollowing: {}, refresh: {}
                    )
                }
        }
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
    }
}

#Preview("For You · Light") {
    ForYouPreview().preferredColorScheme(.light)
}

#Preview("For You · Dark") {
    ForYouPreview().preferredColorScheme(.dark)
}

#Preview("For You · Accessibility") {
    ForYouPreview().dynamicTypeSize(.accessibility3)
}

#Preview("For You · Loading") {
    ForYouPreview(mixes: [], releases: [], isLoading: true)
}

#Preview("For You · Empty") {
    ForYouPreview(mixes: [], releases: [])
}

#Preview("For You · Error") {
    ForYouPreview(mixes: [], releases: [], hasError: true)
}

#Preview("For You · Building and unlock") {
    ForYouPreview(mixes: ForYouPreviewData.unavailableMixes)
}

#Preview("New releases · Light") {
    ForYouReleasesPreview().preferredColorScheme(.light)
}

#Preview("New releases · Dark") {
    ForYouReleasesPreview().preferredColorScheme(.dark)
}

#Preview("New releases · Accessibility") {
    ForYouReleasesPreview().dynamicTypeSize(.accessibility3)
}

#Preview("New releases · Loading") {
    ForYouReleasesPreview(releases: [], isLoading: true)
}

#Preview("New releases · Empty") {
    ForYouReleasesPreview(releases: [])
}

#Preview("New releases · Error") {
    ForYouReleasesPreview(releases: [], hasError: true)
}
#endif
