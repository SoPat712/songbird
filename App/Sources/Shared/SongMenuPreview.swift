import Ambience
import DesignSystem
import Player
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
    /// Makes the menu under the card dark as well.
    var darkensMenu = false
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var titleSize = 16
    @State private var palette: ArtworkPalette?

    private var currentFacts: ItemFacts? { facts ?? factsStore?.facts(for: song.id) }
    private var currentPlayback: PlaybackFacts? { playback ?? factsStore?.playback(for: song.id) }
    private var isExplicit: Bool { currentFacts?.explicit ?? song.isExplicit ?? false }
    private var colors: ArtworkPalette {
        (palette ?? ArtworkPalette.cached(for: song.track.artworkURL))?.nowPlaying ?? .nowPlayingFallback
    }
    private var metadata: String {
        SongFormatting.previewMetadata(
            song, playCount: song.shownPlayCount(factsStore), facts: currentFacts, playback: currentPlayback,
            sound: player?.currentTrack?.id == song.id ? player?.streamFormat?.sound : nil)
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
        .background {
            ZStack {
                colors.background
                AmbientCard(artworkURL: song.track.artworkURL, palette: colors)
            }
        }
        .background { if darkensMenu { DarkHeldMenu() } }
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
/// color scheme, but a held row's follows only its window (`DarkMenuWindow`). The menu comes into the window a moment
/// after its card. Should a later system arrange this differently, the menu keeps the window's look.
private struct DarkHeldMenu: UIViewRepresentable {
    // The card is made before the menu, early enough for the menu to be drawn dark from its first frame.
    func makeUIView(context: Context) -> Finder {
        DarkMenuWindow.shared.lend()
        return Finder()
    }

    func updateUIView(_ view: Finder, context: Context) {}

    static func dismantleUIView(_ view: Finder, coordinator: ()) {
        DarkMenuWindow.shared.giveBack()
    }

    final class Finder: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return DarkMenuWindow.shared.giveBack() }
            guard !darkens() else { return }
            Task { @MainActor [weak self] in
                for _ in 0..<120 {
                    guard let self, self.window != nil, !self.darkens() else { return }
                    try? await Task.sleep(for: .milliseconds(16))
                }
                DarkMenuWindow.shared.giveBack()
            }
        }

        /// Once the menu itself is dark, the window doesn't have to be.
        private func darkens() -> Bool {
            let windows = window?.windowScene?.windows ?? []
            // The menu's container, with the shade over the page, stands directly in a window.
            let tops = windows.flatMap(\.subviews)
            guard let menu = tops.last(where: Self.holdsMenu) ?? tops.flatMap(\.subviews).last(where: Self.holdsMenu)
            else { return false }
            menu.overrideUserInterfaceStyle = .dark
            DarkMenuWindow.shared.giveBack()
            return true
        }

        private static func holdsMenu(_ view: UIView) -> Bool {
            String(describing: type(of: view)).contains("ContextMenu")
        }
    }
}

/// Makes a window dark for the moment in which a held row's menu comes into it. Turned dark only once it was there,
/// the menu showed light first. Every page in the window is told to stay as it is, so nothing is drawn again.
@MainActor
private final class DarkMenuWindow {
    static let shared = DarkMenuWindow()

    private var undo: [@MainActor () -> Void] = []
    private var limit: Task<Void, Never>?

    func lend() {
        guard undo.isEmpty else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for window in scenes.compactMap(\.keyWindow) where window.traitCollection.userInterfaceStyle != .dark {
            var page = window.rootViewController
            while let current = page {
                let style = current.overrideUserInterfaceStyle
                current.overrideUserInterfaceStyle = current.traitCollection.userInterfaceStyle
                undo.append { current.overrideUserInterfaceStyle = style }
                page = current.presentedViewController
            }
            let style = window.overrideUserInterfaceStyle
            window.overrideUserInterfaceStyle = .dark
            // The window first, or its pages would turn dark for a moment.
            undo.insert({ window.overrideUserInterfaceStyle = style }, at: 0)
        }
        // A finger lifted early leaves a card that no menu follows.
        limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.giveBack() }
        }
    }

    func giveBack() {
        limit?.cancel()
        limit = nil
        let steps = undo
        undo = []
        for step in steps { step() }
    }
}
