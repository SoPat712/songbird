import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Opens the sheet that adds songs to the playlist on screen. Without a style of its own, so it fits a menu and a row of
/// buttons alike; gone where songs can't be added.
struct PlaylistAddSongsButton: View {
    let adding: PlaylistAdding

    var body: some View {
        if adding.isOffered {
            Button("Add Songs", systemImage: "plus") { adding.showsSheet = true }
        }
    }
}

/// A playlist without songs, with the way to its first ones.
struct PlaylistWithoutSongs: View {
    let adding: PlaylistAdding

    var body: some View {
        ContentUnavailableView {
            Label("No songs yet", systemImage: "music.note")
        } description: {
            Text("Add songs to this playlist to play it.")
        } actions: {
            PlaylistAddSongsButton(adding: adding)
                .labelStyle(.titleOnly)
                .buttonStyle(.glassProminent)
                .tint(SongbirdColor.accent)
                .foregroundStyle(SongbirdColor.onAccent)
                .controlSize(.large)
        }
    }
}

/// Rows under a playlist's songs with others that go with them; nothing until some were found.
struct PlaylistSuggestionRows: View {
    let adding: PlaylistAdding
    /// While the songs are being moved, or only some of them show.
    let isHidden: Bool
    // Optional: the fixtures show the rows without a player.
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let songs = adding.suggestions.shown
        if adding.isOffered, !isHidden, !songs.isEmpty {
            row { heading }
            // By place, so a song that takes another's fades in where it stood.
            ForEach(Array(songs.enumerated()), id: \.offset) { _, track in
                let song = LibraryTrack(track: track)
                row {
                    PlaylistSuggestionRow(song: song, mark: adding.mark(for: song)) {
                        player?.playNow(track)
                    } add: {
                        adding.tap(song)
                    }
                    .id(track.id)
                    .transition(.opacity)
                }
                .animation(reduceMotion ? nil : SongbirdMotion.quick, value: track.id)
            }
        }
    }

    /// One view for each row: a list builds all its rows whenever it can't count them (`PlaylistContent`).
    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        ZStack { content() }
            .deleteDisabled(true)
            .moveDisabled(true)
            .listRowInsets(EdgeInsets(top: 0, leading: pageMargin, bottom: 0, trailing: pageMargin))
            .listRowSeparator(.hidden)
            // Under a short playlist the page's colors reach this far.
            .listRowBackground(Color.clear)
    }

    private var heading: some View {
        HStack(spacing: SongbirdSpacing.s) {
            SectionHeading(title: String(localized: "Goes well with it"), size: .detail)
            Spacer(minLength: 0)
            Button {
                Task { await adding.showOtherSuggestions() }
            } label: {
                ZStack {
                    if adding.suggestions.isLoading {
                        LoadingDots(size: .small, color: .secondary)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.body.weight(.semibold))
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .foregroundStyle(SongbirdColor.accent)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(adding.suggestions.isLoading)
            .reachesIntoMargin()
            .accessibilityLabel("Suggest other songs")
        }
        .padding(.top, SongbirdSpacing.xxl)
    }
}
