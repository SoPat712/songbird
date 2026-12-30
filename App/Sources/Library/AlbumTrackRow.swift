import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct AlbumTrackRow: View {
    let track: LibraryTrack
    let number: Int
    /// The page itself says the song is the one playing. Without it the row asks the player.
    let marksCurrent: Bool
    /// Nil follows the player; only the current row reads it.
    var isPlaying: Bool? = nil
    /// The service whose own album this is.
    var service: AllstarrProvider? = nil
    /// The server can't be asked. What the phone keeps of a downloaded song says nothing of its plays.
    var isOffline = false
    /// The line to the next song; the last one has none under it.
    var showsDivider = true
    let play: @MainActor () -> Void
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var downloads = DownloadManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.wideSongRow) private var wideSongRow
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var titleSize = 16
    /// The track number's column, which the title starts 12 points after: the title 52 points in, Apple Music's
    /// spacing (from 44, which left the number more space to its right than it needs).
    @ScaledMetric(relativeTo: .subheadline) private var numberWidth = 24

    var body: some View {
        HStack(spacing: 0) {
            button
            // The "…" comes from the row's menu (`songContextMenu(moreInset:)`).
            SongRowMoreSpace()
                .padding(.trailing, pageMargin)
        }
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle()
                    .fill(Color(.separator))
                    .frame(height: 0.5)
                    .padding(.leading, numberWidth + 12)
                    .padding(.trailing, pageMargin)
            }
        }
        // The star first, so it slides with the row.
        // Left of the number, clear of a two-digit one: 2 points right of the margin's middle.
        .modifier(LovedSongMark(song: track, gutterWidth: pageMargin, contentInset: 2))
        .songContextMenu(track, swipeGutter: pageMargin, moreInset: pageMargin)
        // The margin outside the row, so a selecting row's check circle starts at the margin and not at the
        // screen's edge.
        .padding(.leading, pageMargin)
    }

    /// A wide page has the length in a column at the right, as its other song rows (`SongRowLabel`).
    private var hasLengthColumn: Bool { wideSongRow != nil && !dynamicTypeSize.isAccessibilitySize }

    private var isCurrent: Bool {
        marksCurrent || CurrentSong.isCurrent(track.track, player: player, facts: factsStore)
    }

    private var explicitMark: some View { SongTitleExplicitMark(itemId: track.id, isExplicit: track.isExplicit) }

    private var button: some View {
        let isCurrent = isCurrent
        let isPlaying = isCurrent && (self.isPlaying ?? player?.isPlaying ?? false)
        return Button(action: play) {
            HStack(spacing: 12) {
                Group {
                    if isCurrent && !reduceMotion {
                        AlbumPlayingIndicator(isPlaying: isPlaying)
                            .foregroundStyle(SongbirdColor.accent)
                    } else {
                        Text(number.formatted())
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: numberWidth)
                .fixedSize(horizontal: true, vertical: false)
                // The bars replace the number outright; a cross-fade drew them over the number. Only that swap goes
                // unanimated: a blanket transaction also kept the number out of the swipe's slide back, so it sat
                // still while the row and its star moved through it.
                .animation(nil, value: isCurrent)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(MediaTitleFormatting.song(track.track.title))
                            .font(.system(size: titleSize, weight: isCurrent ? .semibold : .medium))
                            .foregroundStyle(isCurrent ? SongbirdColor.accent : Color.primary)
                            // A wrapped title's second line centered under the first on a test phone.
                            .multilineTextAlignment(.leading)
                        if !dynamicTypeSize.isAccessibilitySize { explicitMark }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        // Beside a title in the largest sizes it left too little room for a long word, which broke.
                        if dynamicTypeSize.isAccessibilitySize { explicitMark }
                        Text(
                            SongRowFormatting.subtitle(
                                AlbumFormatting.trackSubtitle(
                                    featuring: track.featuring,
                                    playCount: shownPlayCount),
                                duration: hasLengthColumn ? nil : track.track.duration
                            ))
                        if isDownloaded {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.footnote)
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .animation(reduceMotion ? nil : SongbirdMotion.quick, value: shownPlayCount)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

                if hasLengthColumn {
                    SongRowLength(duration: track.track.duration)
                }
                // The listener's own songs carry their server's mark on every album, not only beside streamed ones:
                // of two album pages one had marks and the other none, which read as something missing.
                SongRowAccessories(itemId: track.id, song: track, marksOwnSongs: true, albumService: service)
                    // On a wide page a song whose mark isn't known yet keeps its place, so the lengths stay in line.
                    .frame(
                        minWidth: hasLengthColumn && factsStore?.isEnabled == true ? 26 : nil, alignment: .trailing)
            }
            .padding(.vertical, 8)
            .frame(minHeight: 60)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(accessibilityLabel(isPlaying: isPlaying))
        .accessibilityHint("Play this song from the album")
    }

    private var shownPlayCount: Int? {
        let count = track.shownPlayCount(factsStore)
        return isOffline && count == 0 ? nil : count
    }

    private var isDownloaded: Bool {
        guard let accountId = accounts?.currentAccountId else { return false }
        return downloads.accountId == accountId && downloads.isDownloaded(track.id)
    }

    private func accessibilityLabel(isPlaying: Bool) -> String {
        var parts = [
            String(localized: "Track \(number.formatted(.number.grouping(.never)))"),
            MediaTitleFormatting.song(track.track.title),
        ]
        if track.isExplicit == true { parts.append(String(localized: "Explicit")) }
        if isCurrent { parts.append(isPlaying ? String(localized: "Now playing") : String(localized: "Paused")) }
        parts.append(
            AlbumFormatting.trackSubtitle(
                featuring: track.featuring, playCount: shownPlayCount))
        if track.track.duration != nil { parts.append(AlbumFormatting.trackDuration(track.track.duration)) }
        return parts.joined(separator: ", ")
    }
}

private struct AlbumPlayingIndicator: View {
    let isPlaying: Bool

    var body: some View {
        let playing = isPlaying
        // Every display frame: three bars cost nothing, and a capped rate read as stutter on ProMotion.
        FrameTimeline(paused: !playing || NowPlayingPresence.shared.coversPages) { date in
            let _ = DebugBodyCount.tick("AlbumPlayingIndicator")
            Canvas { canvas, size in
                let time = date.timeIntervalSinceReferenceDate
                let restingHeights = [0.7, 1.0, 0.5]
                for index in 0..<3 {
                    let fraction =
                        playing
                        ? 0.3 + 0.7 * (sin(time * 5 + Double(index) * 2) + 1) / 2
                        : restingHeights[index]
                    let height = size.height * fraction
                    let rectangle = CGRect(
                        x: CGFloat(index) * size.width / 3,
                        y: size.height - height,
                        width: size.width / 5,
                        height: height
                    )
                    canvas.fill(Path(roundedRect: rectangle, cornerRadius: 1), with: .foreground)
                }
            }
        }
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }
}
