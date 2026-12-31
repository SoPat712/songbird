import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

#if DEBUG
import Persistence
#endif

/// What every list's song row shows, drawn in one place: the cover with its
/// download mark, the title with the explicit mark, a second line ending in the song's length, and at the right the
/// marks of a streamed or kept song, or the library server's mark on one of the listener's own where the list can
/// hold both kinds. The lists differ only in what they wrap this in: their menus, swipes, dividers
/// and what a tap does.
///
/// On a wide page (`wideSongRow`) the length stands at the right, in one column down the list, and so does the album
/// where the row has the room for it.
///
/// Before, eight lists each drew their own copy and they had drifted, the recent searches furthest: smaller, with
/// no marks at all.
struct SongRowLabel: View {
    let song: LibraryTrack
    /// The second line before the length: the artist, or what the list says instead.
    let subtitle: String
    /// The list itself says the song is the one playing. Without it the row asks the player.
    var isCurrent = false
    /// Off where the second line says something else in the length's place, such as when the song was played.
    var showsLength = true
    /// One line each for the title and the second line at ordinary text sizes (playlists, which are long).
    var keepsToOneLine = false
    /// Greys the cover of a song that can't be played with no server.
    var dimsWhenUnavailable = false
    /// Room kept at the right for the marks before their facts arrive, so the words don't move when they do.
    var accessoryWidth: CGFloat? = nil
    /// The listener's own songs carry the library server's mark. Off in a list that is the listener's alone
    /// (Songs, On this iPhone), where the same mark on every row would say nothing.
    var marksOwnSongs = true
    /// Keeps a mark's room on a wide page although the listener's own songs carry none: the list also holds streamed ones,
    /// whose mark pushed their album and length out of the columns.
    var keepsMarkRoom = false
    /// The second line once the album has a column of its own; nil in a list that has no use for that column.
    var besideAlbum: String? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.wideSongRow) private var wideSongRow
    @Environment(\.searchedOrigin) private var searchedOrigin
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    private var oneLine: Bool { keepsToOneLine && !dynamicTypeSize.isAccessibilitySize }
    /// The largest text needs the whole width for the words, on a tablet too.
    private var rowWidth: CGFloat? { dynamicTypeSize.isAccessibilitySize ? nil : wideSongRow }
    private var albumWidth: CGFloat? {
        besideAlbum == nil ? nil : rowWidth.flatMap(WidePage.albumColumnWidth)
    }
    /// Less than a title ever gets beside an album's column. When the sidebar leaves, a list measures its rows' new
    /// heights with the wider column in a row that is still narrow: the title broke into two lines and back, and the
    /// rows slid over each other.
    private var leastTitleWidth: CGFloat? {
        guard let rowWidth, let albumWidth else { return nil }
        let others = 300 + (searchedOrigin == nil ? 0 : SongAlsoOnMarks.columnWidth)
        return max(0, rowWidth - albumWidth - others)
    }
    private var explicitMark: some View { SongTitleExplicitMark(itemId: song.id, isExplicit: song.isExplicit) }
    private var secondLine: String {
        guard rowWidth != nil else {
            return SongRowFormatting.subtitle(subtitle, duration: showsLength ? song.track.duration : nil)
        }
        return SongRowFormatting.subtitle(albumWidth == nil ? subtitle : besideAlbum ?? subtitle, duration: nil)
    }

    var body: some View {
        HStack(spacing: 12) {
            Color.gray.frame(width: 44, height: 44).unlessSkipped("rowCover") { _ in
                cover
                    .songCoverDownloadBadge(itemId: song.id)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    SongRowTitle(song: song, isCurrent: isCurrent, size: titleSize)
                        .lineLimit(oneLine ? 1 : nil)
                    if !dynamicTypeSize.isAccessibilitySize { explicitMark }
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    // Beside a title in the largest sizes it left too little room for a long word, which broke.
                    if dynamicTypeSize.isAccessibilitySize { explicitMark }
                    Text(secondLine)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(oneLine ? 1 : nil)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            // A title that needs a line more or fewer than before stays with its row while the sidebar moves.
            .unlessSkipped("rowTitleGroup") { $0.geometryGroup() }
            .frame(minWidth: leastTitleWidth, maxWidth: .infinity, alignment: .leading)
            if let albumWidth {
                Text(MediaTitleFormatting.knownAlbum(song.track.album) ?? "")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(oneLine ? 1 : 2)
                    .frame(width: albumWidth, alignment: .leading)
                    // While the sidebar moves, the name breaks into its new lines at once: at every width between it
                    // broke into others, which slid over each other.
                    .transaction(value: albumWidth) { $0.animation = nil }
                    .geometryGroup()
                    // The column around it grows and shrinks with the row, and shows only what fits in it. A second line
                    // that the row isn't high enough for yet stays whole.
                    .frame(width: albumWidth, alignment: .leading)
                    .padding(.vertical, 20)
                    .clipped()
                    .padding(.vertical, -20)
            }
            if rowWidth != nil {
                if let searchedOrigin {
                    SongAlsoOnMarks(itemId: song.id, origin: searchedOrigin)
                        .frame(width: SongAlsoOnMarks.columnWidth, alignment: .trailing)
                }
                SongRowLength(duration: song.track.duration)
                // The mark's room is kept in rows without one, so the lengths stand under each other.
                Color.clear.frame(height: 1).unlessSkipped("rowMarks") { _ in
                    SongRowAccessories(itemId: song.id, song: song, marksOwnSongs: marksOwnSongs)
                }
                .frame(
                    minWidth: (marksOwnSongs || keepsMarkRoom) && factsStore?.isEnabled == true ? 26 : nil,
                    alignment: .trailing)
            } else if let accessoryWidth {
                SongRowAccessories(itemId: song.id, song: song, marksOwnSongs: marksOwnSongs)
                    .frame(width: accessoryWidth, height: 44, alignment: .trailing)
            } else {
                SongRowAccessories(itemId: song.id, song: song, marksOwnSongs: marksOwnSongs)
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 60)
        .contentShape(.rect)
    }

    @ViewBuilder
    private var cover: some View {
        let image = ArtworkImage(
            url: song.track.artworkURL, item: song.track.coverItem, cornerRadius: SongbirdRadius.coverRow
        )
        .frame(width: 44, height: 44)
        if dimsWhenUnavailable {
            image.offlineSongCover(song.id)
        } else {
            image
        }
    }
}

extension CurrentSong {
    /// By its id, or by the recording the server matched both to: Home can list a song by the library's id while it
    /// plays by a service's.
    @MainActor
    static func isCurrent(_ track: PlayableTrack, player: PlayerController?, facts: ItemFactsStore?) -> Bool {
        isSame(track, as: player?.currentTrack) { facts?.facts(for: $0)?.canonicalRecordingId }
    }
}

/// A song's title in a list, in the accent color while the song plays. A view of its own, so another song starting
/// draws the titles again and not the rows.
private struct SongRowTitle: View {
    let song: LibraryTrack
    let isCurrent: Bool
    let size: CGFloat
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?

    var body: some View {
        let isPlaying = isCurrent || CurrentSong.isCurrent(song.track, player: player, facts: factsStore)
        Text(MediaTitleFormatting.song(song.track.title))
            .font(.system(size: size, weight: isPlaying ? .semibold : .medium))
            .foregroundStyle(isPlaying ? SongbirdColor.accent : Color.primary)
    }
}

/// Says with VoiceOver what the title's color shows: that this row's song is the one playing, or paused.
private struct PlayingSongValue: ViewModifier {
    let track: PlayableTrack?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?

    private var value: String {
        guard let player, let track, CurrentSong.isCurrent(track, player: player, facts: factsStore) else { return "" }
        return player.isPlaying ? String(localized: "Now playing") : String(localized: "Paused")
    }

    func body(content: Content) -> some View {
        content.accessibilityValue(value)
    }
}

extension View {
    /// For a song row that puts its own words together for VoiceOver.
    func saysWhilePlaying(_ track: PlayableTrack?) -> some View { modifier(PlayingSongValue(track: track)) }
}

/// A song's length in the column wide rows have for it, right-aligned so the minutes stand under each other.
struct SongRowLength: View {
    let duration: TimeInterval?
    @ScaledMetric(relativeTo: .footnote) private var width = 36

    /// Nothing for a song whose length the server doesn't know.
    private var text: String {
        guard let duration, duration.isFinite, duration > 0 else { return "" }
        return AlbumFormatting.trackDuration(duration)
    }

    var body: some View {
        Text(text)
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()
            // A song of more than an hour reaches into the gap before it, so the column in front stays in line.
            .frame(width: width, alignment: .trailing)
    }
}

struct LibrarySongRow: View {
    let song: LibraryTrack
    let subtitle: String
    let play: @MainActor () -> Void
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.pageMargin) private var pageMargin
    var showsContextMenu = true
    /// Library lists keep the divider from the title.
    var isLibraryList = false
    /// Off on the Songs page, which holds only the listener's own (`SongRowLabel.marksOwnSongs`).
    var marksOwnSongs = true
    /// The second line beside the album's own column, where it says more than the artist (`SongRowLabel`).
    var besideAlbum: String?

    var body: some View {
        Group {
            if showsContextMenu {
                button.songRowMenus(song, gutter: pageMargin)
            } else {
                HStack(spacing: 0) {
                    button
                    SongRowMoreLabel().reachesIntoMargin().accessibilityHidden(true)
                }
                .modifier(LovedSongMark(song: song, gutterWidth: pageMargin))
            }
        }
        .overlay(alignment: .bottom) {
            if isLibraryList {
                Rectangle()
                    .fill(Color(.separator))
                    .frame(height: 0.5)
                    .padding(.leading, 56)
            }
        }
    }

    private var button: some View {
        Button(action: play) {
            SongRowLabel(
                song: song, subtitle: subtitle, dimsWhenUnavailable: true, marksOwnSongs: marksOwnSongs,
                besideAlbum: besideAlbum ?? MediaTitleFormatting.artist(song.track.artist))
        }
        .buttonStyle(.plain)
        .unlessSkipped("rowHover") { $0.hoverEffect(.highlight, isEnabled: usesTabletLayout) }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            [
                MediaTitleFormatting.song(song.track.title),
                song.isExplicit == true ? String(localized: "Explicit") : nil, subtitle,
                AlbumFormatting.trackDuration(song.track.duration),
            ].compactMap { $0 }.joined(separator: ", ")
        )
        .saysWhilePlaying(song.track)
        .accessibilityHint("Play song")
    }
}

#if DEBUG
/// Supplies an empty account store for song-row menus in server-free previews.
struct SongRowsPreview<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var accounts: AccountManager?
    @State private var router = BrowseRouter()

    var body: some View {
        Group {
            if let accounts {
                content()
                    .environment(accounts)
                    .environment(router)
            } else {
                LoadingDots()
            }
        }
        .task {
            guard accounts == nil else { return }
            let database = try? await Task.detached { try AppDatabase.makeInMemory() }.value
            guard !Task.isCancelled, let database else { return }
            let identity = ClientIdentity(version: "1.0", deviceName: "Preview", deviceId: "song-rows-preview")
            accounts = AccountManager(
                database: database, tokens: InMemoryTokenStore(), identity: identity,
                auth: JellyfinAuthClient(identity: identity)
            )
        }
    }
}

private struct SongRowsSample: View {
    private let song = LibraryTrack(
        track: PlayableTrack(id: "paper-boats", title: "Paper Boats", artist: "Juno Reyes", duration: 201),
        playCount: 1_200, isFavorite: true, isExplicit: true
    )

    var body: some View {
        VStack(spacing: 16) {
            LibrarySongRow(song: song, subtitle: song.track.artist, play: {}, isLibraryList: true)
                .padding(.leading, SongbirdSpacing.page)
            AlbumTrackRow(track: song, number: 2, marksCurrent: false, play: {})
        }
        .padding(.trailing, 4)
    }
}

#Preview("Song rows") {
    SongRowsPreview { SongRowsSample() }
}

#Preview("Song rows · Accessibility") {
    SongRowsPreview { SongRowsSample() }
        .dynamicTypeSize(.accessibility5)
}
#endif
