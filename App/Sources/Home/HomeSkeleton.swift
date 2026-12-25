import DesignSystem
import SongbirdModels
import SwiftUI

struct HomeSkeleton: View {
    let now: Date
    var section: HomeLoadingSection? = nil
    /// Offline with nothing saved for the section, the same shapes stand still: nothing is on its way.
    var isStill = false
    /// It stands in for one of two sections beside each other, and has half the page and so many rows.
    var rowsOfPair: Int?
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin

    /// As many of each as the section shows, so nothing under it moves when the real ones arrive.
    private var feed: HomeFeed { widePage == nil ? Self.phoneFeed : Self.wideFeed }

    var body: some View {
        Group {
            if isStill { shapes } else { shapes.shimmering() }
        }
        // The stand-in tiles are nobody's music: offline they aren't dimmed as "not on this iPhone".
        .environment(\.onPhoneIndex, nil)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isStill ? Text("Nothing saved to show offline") : Text("Loading Home"))
    }

    private var shapes: some View {
        Group {
            if section == .releases {
                VStack(alignment: .leading, spacing: 12) {
                    RoundedRectangle(cornerRadius: SongbirdRadius.mark)
                        .fill(Color(.systemGray5))
                        .frame(width: 150, height: 22)
                    RoundedRectangle(cornerRadius: SongbirdRadius.cardLarge)
                        .fill(Color(.systemGray5))
                        .frame(height: 176)
                }
                .padding(.horizontal, pageMargin)
                .revealSlot(HomeSections.firstSlot(.releases))
            } else {
                AnyView(
                    HomeSections(
                        feed: HomeFeed(
                            madeForYou: section == nil || section == .mixes ? feed.madeForYou : [],
                            jumpBackIn: section == nil || section == .jumpBackIn ? feed.jumpBackIn : [],
                            recentlyPlayed: section == nil || section == .recentlyPlayed
                                ? feed.recentlyPlayed : [],
                            albums: section == .albums ? feed.albums : HomeAlbums()
                        ),
                        now: now,
                        playMix: { _ in },
                        playSong: { _ in },
                        showsSongContextMenus: false,
                        rowsOfPair: rowsOfPair
                    )
                    .redacted(reason: .placeholder))
            }
        }
    }

    private static let phoneFeed = standIns(mixes: 2, songs: 4, albums: 4)
    /// Enough for the largest page, which shows no more of each than it has room for.
    private static let wideFeed = standIns(mixes: 12, songs: 10, albums: 10, jumps: 20)

    private static func standIns(mixes: Int, songs: Int, albums: Int, jumps: Int = 6) -> HomeFeed {
        let tracks = (0..<songs).map { index in
            PlayableTrack(id: "loading-\(index)", title: "Song title", artist: "Artist name", duration: 230)
        }
        return HomeFeed(
            madeForYou: (0..<mixes).map { index in
                Mix(
                    id: "loading-mix-\(index)", title: index.isMultiple(of: 2) ? "Heavy Rotation" : "Long Lost",
                    reason: "Your most played, last 30 days", tracks: Array(tracks.prefix(4)), coverURLs: [])
            },
            jumpBackIn: (0..<jumps).map { index in
                .album(
                    AlbumSummary(id: "loading-album-\(index)", title: "Album title", artist: "Artist name"),
                    playedAt: .distantPast)
            },
            recentlyPlayed: tracks.map { RecentPlay(song: LibraryTrack(track: $0), playedAt: .distantPast) },
            albums: HomeAlbums(
                recentlyAdded: (0..<albums).map { index in
                    AlbumSummary(id: "loading-added-\(index)", title: "Album title", artist: "Artist name")
                })
        )
    }
}
