import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// On the player, whose page is dark in light mode too, the menus of held songs are dark with it.
    @Entry var heldMenusAreDark = false
}

/// The card over a held song's menu: white words on the cover's own color, as on Up Next's card for the next song.
struct SongMenuPreview: View {
    let song: LibraryTrack
    var facts: ItemFacts? = nil
    var playback: PlaybackFacts? = nil
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.heldMenusAreDark) private var heldMenusAreDark
    @ScaledMetric(relativeTo: .body) private var titleSize = 16
    @State private var palette: ArtworkPalette?

    private var currentFacts: ItemFacts? { facts ?? factsStore?.facts(for: song.id) }
    private var currentPlayback: PlaybackFacts? { playback ?? factsStore?.playback(for: song.id) }
    private var isExplicit: Bool { currentFacts?.explicit ?? song.isExplicit ?? false }
    private var background: LinearGradient {
        let cover = (palette ?? ArtworkPalette.cached(for: song.track.artworkURL))?.nowPlaying ?? .nowPlayingFallback
        return LinearGradient(
            colors: [cover.background.mix(with: .white, by: 0.12), cover.background.mix(with: .black, by: 0.4)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    private var metadata: String {
        SongFormatting.previewMetadata(
            song, playCount: song.shownPlayCount(factsStore), facts: currentFacts, playback: currentPlayback)
    }

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))

        layout {
            ArtworkImage(url: song.track.artworkURL, cornerRadius: 8)
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(MediaTitleFormatting.song(song.track.title))
                        .font(.system(size: titleSize, weight: .bold))
                    if isExplicit {
                        ExplicitBadge()
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                }
                let subtitle = SongFormatting.artistAndDuration(song.track)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.75))
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let provider = factsStore?.source(for: currentFacts, playback: currentPlayback).provider {
                        SongProviderIcon(provider: provider)
                            .accessibilityHidden(true)
                    }
                    // The line keeps its height until the song's facts are there.
                    Text(metadata.isEmpty ? " " : metadata)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        // About the menu's width, so iOS centers the card over the row and the menu lines up under it.
        .frame(idealWidth: 300, maxWidth: 300, alignment: .leading)
        .foregroundStyle(.white)
        // The system rounds the card, more than any shape drawn here would.
        .background { background }
        .background { if heldMenusAreDark { DarkHeldMenu() } }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [
                MediaTitleFormatting.song(song.track.title),
                isExplicit ? "Explicit" : nil,
                SongFormatting.artistAndDuration(song.track),
                metadata.isEmpty ? nil : metadata,
            ].compactMap { $0 }.joined(separator: ", ")
        )
        .task(id: song.id) {
            factsStore?.request([song.id])
            palette = await ArtworkPalette.load(from: song.track.artworkURL)
        }
        .onChange(of: factsStore?.generation) {
            factsStore?.request([song.id])
        }
    }
}

/// Placed in a held row's card, makes the menu under that card dark. The menu of a `Menu` button follows the button's
/// color scheme, but a held row's follows only its window, and turning the whole window dark would draw every page
/// behind the player again. The menu stands in the window by the time its card does. Should a later system arrange
/// this differently, the menu keeps the window's look.
private struct DarkHeldMenu: UIViewRepresentable {
    func makeUIView(context: Context) -> Finder { Finder() }

    func updateUIView(_ view: Finder, context: Context) {}

    final class Finder: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !darkens() else { return }
            Task { @MainActor [weak self] in
                for _ in 0..<12 {
                    guard let self, !self.darkens() else { return }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
        }

        private func darkens() -> Bool {
            guard
                let menu = window?.subviews.last(where: { String(describing: type(of: $0)).contains("ContextMenu") })
            else { return false }
            menu.overrideUserInterfaceStyle = .dark
            return true
        }
    }
}
