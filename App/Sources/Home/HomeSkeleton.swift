import DesignSystem
import SongbirdModels
import SwiftUI

struct HomeSkeleton: View {
    let now: Date
    var section: HomeLoadingSection? = nil
    /// Offline with nothing saved for the section, the same shapes stand still: nothing is on its way.
    var isStill = false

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
                .padding(.horizontal, SongbirdSpacing.page)
                .revealSlot(HomeSections.firstSlot(.releases))
            } else {
                AnyView(
                    HomeSections(
                        feed: HomeFeed(
                            madeForYou: section == nil || section == .mixes ? Self.feed.madeForYou : [],
                            jumpBackIn: section == nil || section == .jumpBackIn ? Self.feed.jumpBackIn : [],
                            recentlyPlayed: section == nil || section == .recentlyPlayed
                                ? Self.feed.recentlyPlayed : [],
                            albums: section == .albums ? Self.feed.albums : HomeAlbums()
                        ),
                        now: now,
                        playMix: { _ in },
                        playSong: { _ in },
                        showsSongContextMenus: false
                    )
                    .redacted(reason: .placeholder))
            }
        }
    }

    private static let feed: HomeFeed = {
        let tracks = (0..<4).map { index in
            PlayableTrack(id: "loading-\(index)", title: "Song title", artist: "Artist name", duration: 230)
        }
        return HomeFeed(
            madeForYou: [
                Mix(
                    id: "loading-rotation", title: "Heavy Rotation", reason: "Your most played, last 30 days",
                    tracks: tracks, coverURLs: []),
                Mix(
                    id: "loading-lost", title: "Long Lost", reason: "Rediscover your library", tracks: tracks,
                    coverURLs: []),
            ],
            jumpBackIn: (0..<6).map { index in
                .album(
                    AlbumSummary(id: "loading-album-\(index)", title: "Album title", artist: "Artist name"),
                    playedAt: .distantPast)
            },
            recentlyPlayed: tracks.map { RecentPlay(song: LibraryTrack(track: $0), playedAt: .distantPast) },
            albums: HomeAlbums(
                recentlyAdded: (0..<4).map { index in
                    AlbumSummary(id: "loading-added-\(index)", title: "Album title", artist: "Artist name")
                })
        )
    }()
}
