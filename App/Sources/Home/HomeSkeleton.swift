import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

struct HomeSkeleton: View {
    let clock: HomeClock
    let section: HomeLoadingSection
    /// Offline with nothing saved for the section, the same shapes stand still: nothing is on its way.
    var isStill = false
    /// It stands in for one of two sections beside each other, and has half the page and so many rows.
    var rowsOfPair: Int?
    /// The section's first reveal slot, so that each shape goes as the row in its place comes.
    var firstSlot = 0
    /// Between the margins, where the Play now cards share the page (`HomePlayNowRow`).
    var room: CGFloat?
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin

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

    @ViewBuilder
    private var shapes: some View {
        switch section {
        case .releases:
            VStack(alignment: .leading, spacing: 12) {
                RoundedRectangle(cornerRadius: SongbirdRadius.mark)
                    .fill(Color(.systemGray5))
                    .frame(width: 150, height: 22)
                RoundedRectangle(cornerRadius: SongbirdRadius.cardLarge)
                    .fill(Color(.systemGray5))
                    .frame(height: 176)
            }
            .padding(.horizontal, pageMargin)
            .revealSlot(firstSlot)
        case .playNow:
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title: section.title)
                    .redacted(reason: .placeholder)
                    .padding(.horizontal, pageMargin)
                HomePlayNowRow(cards: nil, room: room)
            }
            .revealSlot(firstSlot)
        default:
            // As many of each as the section shows, so nothing under it moves when the real ones arrive.
            let standIns = widePage == nil ? Self.phone : Self.wide
            AnyView(
                HomeSections(
                    feed: standIns, clock: clock, order: [section], playSong: { _ in }, showsSongContextMenus: false,
                    rowsOfPair: rowsOfPair, storedMixes: Self.mixes(at: clock.now), slotOffset: firstSlot
                )
                .redacted(reason: .placeholder))
        }
    }

    /// Still being built, so their cards ask nobody for covers.
    private static func mixes(at now: Date) -> [HomeStoredMix] {
        (0..<12).map { index in
            HomeStoredMix(
                summary: AllstarrMix(
                    id: "loading-mix-\(index)", kind: "", name: "Heavy Rotation", description: "", state: .building,
                    itemCount: 0, duration: 0, updatedAt: now.addingTimeInterval(-180), coverURL: nil, inApps: false,
                    playlistId: nil),
                coverURLs: [])
        }
    }

    private static let phone = standIns(songs: 4, albums: 4, jumps: 6)
    /// Enough for the largest page, which shows no more of each than it has room for.
    private static let wide = standIns(songs: 10, albums: 10, jumps: 20)

    private static func standIns(songs: Int, albums: Int, jumps: Int) -> HomeFeed {
        let covers = (0..<albums).map { index in
            AlbumSummary(id: "loading-album-\(index)", title: "Album title", artist: "Artist name")
        }
        return HomeFeed(
            madeForYou: [],
            jumpBackIn: (0..<jumps).map { index in
                .album(
                    AlbumSummary(id: "loading-jump-\(index)", title: "Album title", artist: "Artist name"),
                    playedAt: .distantPast)
            },
            recentlyPlayed: (0..<songs).map { index in
                RecentPlay(
                    song: LibraryTrack(
                        track: PlayableTrack(
                            id: "loading-\(index)", title: "Song title", artist: "Artist name", duration: 230)),
                    playedAt: .distantPast)
            },
            albums: HomeAlbums(recentlyAdded: covers, mostPlayed: covers)
        )
    }
}
