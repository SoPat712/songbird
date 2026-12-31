import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The round plus at the end of a song's row: a tick once the song is in the playlist, an arrow after a failure.
private struct PlaylistAddSymbol: View {
    let mark: PlaylistAddMark
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var name: String {
        switch mark {
        case .canAdd: "plus.circle"
        case .added, .alreadyThere: "checkmark.circle.fill"
        case .addFailed, .removeFailed: "arrow.clockwise.circle.fill"
        }
    }

    private var color: Color {
        switch mark {
        case .canAdd, .added: SongbirdColor.accent
        case .alreadyThere: .secondary
        case .addFailed, .removeFailed: Color(.systemOrange)
        }
    }

    var body: some View {
        Image(systemName: name)
            .font(.title2)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(color)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: mark)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .accessibilityHidden(true)
    }
}

extension PlaylistAddMark {
    fileprivate var spoken: String {
        switch self {
        case .canAdd: ""
        case .added, .alreadyThere: String(localized: "In this playlist")
        case .addFailed, .removeFailed: failure ?? ""
        }
    }

    fileprivate var hint: LocalizedStringKey {
        switch self {
        case .canAdd: "Adds the song to the playlist"
        case .added: "Removes the song from the playlist"
        case .alreadyThere: ""
        case .addFailed, .removeFailed: "Tries again"
        }
    }

    /// The row's second line in place of the artist.
    fileprivate var failure: String? {
        switch self {
        case .addFailed: String(localized: "Couldn't be added. Try again.")
        case .removeFailed: String(localized: "Couldn't be removed. Try again.")
        case .canAdd, .added, .alreadyThere: nil
        }
    }
}

extension LibraryTrack {
    /// Its name for VoiceOver, with the artist and length.
    fileprivate var spokenAsRow: String {
        [
            MediaTitleFormatting.song(track.title), isExplicit == true ? String(localized: "Explicit") : nil,
            SongRowFormatting.subtitle(MediaTitleFormatting.artist(track.artist), duration: track.duration),
        ].compactMap(\.self).joined(separator: ", ")
    }
}

/// A song in the sheet of Add Songs. Nothing plays there, so a tap anywhere on the row does what its plus says.
struct PlaylistAddRow: View {
    let song: LibraryTrack
    var origin: SearchResultOrigin?
    let mark: PlaylistAddMark
    let tap: @MainActor () -> Void
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        let artist = MediaTitleFormatting.artist(song.track.artist)
        Button(action: tap) {
            HStack(spacing: SongbirdSpacing.xs) {
                SongRowLabel(
                    song: song, subtitle: mark.failure ?? artist, showsLength: !mark.hasFailed,
                    besideAlbum: mark.failure ?? artist
                )
                .environment(\.searchedOrigin, origin)
                PlaylistAddSymbol(mark: mark).reachesIntoMargin()
            }
        }
        .buttonStyle(.plain)
        .disabled(mark == .alreadyThere)
        .sensoryFeedback(.selection, trigger: mark.isIn)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [song.spokenAsRow, origin?.alsoOnLabel(for: .song(song))].compactMap(\.self).joined(separator: ", ")
        )
        .accessibilityValue(mark.spoken)
        .accessibilityHint(mark.hint)
        .accessibilityAddTraits(mark.isIn ? [.isButton, .isSelected] : .isButton)
        .modifier(LovedSongMark(song: song, gutterWidth: pageMargin))
        .overlay(alignment: .bottom) { PlaylistRowDivider() }
    }
}

/// A suggested song under a playlist's own: the row plays it, its plus adds it.
struct PlaylistSuggestionRow: View {
    let song: LibraryTrack
    let mark: PlaylistAddMark
    let play: @MainActor () -> Void
    let add: @MainActor () -> Void
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.usesTabletLayout) private var usesTabletLayout

    var body: some View {
        HStack(spacing: SongbirdSpacing.xs) {
            playButton
            Button(action: add) { PlaylistAddSymbol(mark: mark) }
                .buttonStyle(.plain)
                .reachesIntoMargin()
                .sensoryFeedback(.selection, trigger: mark.isIn)
                .accessibilityLabel("Add \(MediaTitleFormatting.song(song.track.title)) to the playlist")
                .accessibilityValue(mark.spoken)
                .accessibilityAddTraits(mark.isIn ? .isSelected : [])
        }
        .overlay(alignment: .bottom) { PlaylistRowDivider() }
    }

    private var playButton: some View {
        let artist = MediaTitleFormatting.artist(song.track.artist)
        return Button(action: play) {
            SongRowLabel(
                song: song, subtitle: mark.failure ?? artist, showsLength: !mark.hasFailed, keepsToOneLine: true,
                besideAlbum: mark.failure ?? artist)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(song.spokenAsRow)
        .saysWhilePlaying(song.track)
        .accessibilityHint("Play song. Touch and hold for song actions.")
        .songContextMenu(song, swipes: [])
        .modifier(LovedSongMark(song: song, gutterWidth: pageMargin))
    }
}

private struct PlaylistRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(height: 0.5)
            .padding(.leading, 56)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
