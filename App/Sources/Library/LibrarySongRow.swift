import DesignSystem
import SongbirdModels
import SwiftUI

#if DEBUG
import Persistence
import ServerKit
#endif

/// What every list's song row shows, drawn in one place: the cover with its
/// download mark, the title with the explicit mark, a second line ending in the song's length, and at the right the
/// marks of a streamed or kept song, or the library server's mark on one of the listener's own where the list can
/// hold both kinds. The lists differ only in what they wrap this in: their menus, swipes, dividers
/// and what a tap does.
///
/// Before, eight lists each drew their own copy and they had drifted, the recent searches furthest: smaller, with
/// no marks at all.
struct SongRowLabel: View {
    let song: LibraryTrack
    /// The second line before the length: the artist, or what the list says instead.
    let subtitle: String
    /// The song is the one playing, in a list that says so.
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    private var oneLine: Bool { keepsToOneLine && !dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        HStack(spacing: 12) {
            cover
                .songCoverDownloadBadge(itemId: song.id)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(MediaTitleFormatting.song(song.track.title))
                        .font(.system(size: titleSize, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? SongbirdColor.accent : Color.primary)
                        .lineLimit(oneLine ? 1 : nil)
                    SongTitleExplicitMark(itemId: song.id, isExplicit: song.isExplicit)
                }
                Text(SongRowFormatting.subtitle(subtitle, duration: showsLength ? song.track.duration : nil))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(oneLine ? 1 : nil)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let accessoryWidth {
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

struct LibrarySongRow: View {
    let song: LibraryTrack
    let subtitle: String
    let play: @MainActor () -> Void
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    var showsContextMenu = true
    /// Library lists keep the divider from the title.
    var isLibraryList = false
    /// Off on the Songs page, which holds only the listener's own (`SongRowLabel.marksOwnSongs`).
    var marksOwnSongs = true

    var body: some View {
        Group {
            if showsContextMenu {
                button.songRowMenus(song, gutter: SongbirdSpacing.page)
            } else {
                HStack(spacing: 0) {
                    button
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                }
                .modifier(LovedSongMark(song: song, gutterWidth: SongbirdSpacing.page))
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
            SongRowLabel(song: song, subtitle: subtitle, dimsWhenUnavailable: true, marksOwnSongs: marksOwnSongs)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [
                MediaTitleFormatting.song(song.track.title),
                song.isExplicit == true ? String(localized: "Explicit") : nil, subtitle,
                AlbumFormatting.trackDuration(song.track.duration),
            ].compactMap { $0 }.joined(separator: ", ")
        )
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
            AlbumTrackRow(track: song, number: 2, isCurrent: false, play: {})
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
