import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The places a song can play from as a page of its own, for VoiceOver: its list of a song's actions has no submenus.
/// Every version of a song, other recordings too, is in `WrongSongSheet`.
struct PlayFromSheet: View {
    let track: PlayableTrack
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    private let picker = SourcePicker.shared

    private var context: SourcePicker.Context {
        SourcePicker.Context(accounts: accounts, player: player, factsStore: factsStore)
    }

    var body: some View {
        let offer = picker.offers[track.id]
        let choices = offer?.choices
        PlayFromContent(
            track: track, choices: choices, ticked: picker.ticked(for: track.id, in: context),
            isLoading: choices == nil && offer?.isLoading ?? true, hasLoadError: offer?.hasFailed == true,
            cancel: { dismiss() },
            choose: {
                picker.choose($0, for: track, startsSong: true, in: context)
                dismiss()
            }, retry: { picker.load(track.id, isRetry: true, in: context) }
        )
        #if DEBUG
        .debugRouteLoaded("play-from", when: choices != nil)
        #endif
        .task { picker.load(track.id, in: context) }
        .onChange(of: picker.serviceHeard(of: track.id, in: context)) { _, service in
            picker.hear(service, for: track.id, in: context)
        }
        .allstarrSheetTheme(artworkURL: track.artworkURL)
    }
}

private struct PlayFromContent: View {
    let track: PlayableTrack
    /// Nil for a song the server has nothing on.
    let choices: PlayFromChoices?
    let ticked: PlayFromChoice?
    let isLoading: Bool
    let hasLoadError: Bool
    let cancel: @MainActor () -> Void
    let choose: @MainActor (PlayFromChoice) -> Void
    let retry: @MainActor () -> Void
    @Environment(\.allstarrSheetPalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var markSize: CGFloat = 24

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(
                        "Pick where “\(MediaTitleFormatting.song(track.title))” plays from. This only changes it for you."
                    )
                    .font(.subheadline)
                    .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    list
                }
                .padding(.bottom, 20)
            }
            .navigationTitle(
                String(localized: "Play From", comment: "Title of the sheet for choosing a song's source.")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close, action: cancel)
                        .tint(.primary)
                        .accessibilityLabel("Close")
                }
            }
            .phoneLandscapeReadingWidth()
        }
    }

    @ViewBuilder private var list: some View {
        if isLoading {
            LoadingDots(color: palette.primaryText)
                .frame(maxWidth: .infinity, minHeight: 160)
                .accessibilityLabel("Loading song versions")
        } else if hasLoadError {
            ContentUnavailableView {
                Label("Couldn't load versions", systemImage: "music.note")
            } actions: {
                Button("Try Again", action: retry)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Try loading song versions again")
            }
        } else if let choices, !choices.places.isEmpty {
            VStack(spacing: 0) {
                row(
                    .automatic, name: String(localized: "Automatic", comment: "The server picks a song's source."),
                    detail: String(localized: "allstarr picks the source")
                ) {
                    Image(systemName: "wand.and.sparkles")
                        .font(.system(size: markSize * 0.75, weight: .medium))
                }
                ForEach(choices.places) { place in
                    Rectangle()
                        .fill(palette.primaryText.opacity(0.12))
                        .frame(height: 0.5)
                        .padding(.leading, 14 + markSize + 14)
                    row(
                        .candidate(place.id), name: choices.name(of: place),
                        detail: MediaTitleFormatting.knownAlbum(place.album),
                        length: place.duration.map(AllstarrPresentation.duration)
                    ) {
                        SongProviderIcon(provider: place.provider, size: markSize)
                    }
                }
            }
            .allstarrGlassCard(cornerRadius: SongbirdRadius.card)
            .padding(.horizontal, 16)
        } else {
            Text("Your server has no other versions of this song yet.")
                .font(.subheadline)
                .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
                .padding(.horizontal, 20)
        }
    }

    private func row(
        _ choice: PlayFromChoice, name: String, detail: String?, length: String? = nil,
        @ViewBuilder mark: () -> some View
    ) -> some View {
        let isChosen = ticked == choice
        let detail = [detail, length].compactMap(\.self).filter { !$0.isEmpty }
        return Button {
            choose(choice)
        } label: {
            HStack(spacing: 14) {
                mark()
                    .frame(width: markSize, height: markSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name)
                        .font(.body.weight(isChosen ? .semibold : .regular))
                    if !detail.isEmpty {
                        detailLine(detail)
                            .font(.footnote)
                            .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if isChosen {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.bold))
                }
            }
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 58)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: ([name] + detail).joined(separator: ", ")))
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }

    /// The album it is on there and how long it is, which tell a single from the album and a clean cut from the full
    /// one. The tick takes some of the line's room: the album gives way to it and not the length, and no row gets
    /// higher by being chosen.
    @ViewBuilder
    private func detailLine(_ parts: [String]) -> some View {
        if let first = parts.first, parts.count > 1, !typeSize.isAccessibilitySize {
            HStack(spacing: 0) {
                Text(verbatim: first).lineLimit(1).truncationMode(.tail)
                Text(verbatim: " · " + parts.dropFirst().joined(separator: " · ")).fixedSize()
            }
        } else {
            Text(verbatim: parts.joined(separator: " · "))
        }
    }
}

#Preview("Play from") {
    func candidate(_ id: String, _ provider: String, _ album: String, _ duration: Double) -> AllstarrMatchCandidate {
        AllstarrMatchCandidate(
            id: id, title: "Two Moons Over Ohio", artist: "Juno Reyes", album: album, duration: duration, isrc: nil,
            provider: AllstarrProvider(id: provider.lowercased(), name: provider, iconURL: nil), isExternal: true,
            confidence: 0.98, reasons: [])
    }
    let places = [
        candidate("a", "Tidal", "Paper Moons", 252), candidate("b", "Deezer", "Paper Moons", 252),
        candidate("c", "Qobuz", "Two Moons Over Ohio", 249),
    ]
    return PlayFromContent(
        track: PlayableTrack(id: "song", title: "Two Moons Over Ohio", artist: "Juno Reyes"),
        choices: PlayFromChoices(
            AllstarrMatch(
                state: "matched", confidence: 0.98, authority: "automatic", current: places[0], candidates: places,
                revision: "1")),
        ticked: .automatic, isLoading: false, hasLoadError: false, cancel: {}, choose: { _ in }, retry: {}
    )
    .allstarrSheetPreview()
}
