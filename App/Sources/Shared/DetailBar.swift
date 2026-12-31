import DesignSystem
import PlaybackEngine
import Player
import SongbirdModels
import SwiftUI

/// Whether a page's cover has scrolled away under the bar: the one thing about its scrolling that anything is drawn from.
/// Only the bar reads it, so that the page itself isn't built again when it changes.
@MainActor
@Observable
final class DetailBarScroll {
    fileprivate(set) var coverHasLeft = false
}

/// What the top bar shows then: the page's cover and name, and Play.
struct DetailBar<Cover: View> {
    let title: String
    var shape = DetailCoverShape.square
    /// The covers the ground takes its colors from (`DetailHeader`).
    let covers: [URL]?
    var item: String?
    var openedFrom: URL?
    let canPlay: Bool
    /// Whether a queue that began there is this page's list: then the button is Pause.
    let isPlaying: @MainActor (QueueContext) -> Bool
    let play: @MainActor (Int?, Bool) -> Void
    @ViewBuilder let cover: Cover
}

extension View {
    /// The top bar of a page with a `DetailHeader`: the page's own buttons, and before them, once the cover has left, its
    /// small cover, its name and Play. Set on the page; its scroll view gets `followsDetailCover`.
    func detailBar<Cover: View, Buttons: ToolbarContent>(
        _ bar: DetailBar<Cover>, scroll: DetailBarScroll, @ToolbarContentBuilder buttons: () -> Buttons
    ) -> some View {
        modifier(DetailBarItems(bar: bar, scroll: scroll, buttons: buttons()))
    }

    /// The same for a page without buttons of its own.
    func detailBar<Cover: View>(_ bar: DetailBar<Cover>, scroll: DetailBarScroll) -> some View {
        detailBar(bar, scroll: scroll) { ToolbarItemGroup(placement: .topBarTrailing) {} }
    }

    /// Tells the bar when the page's cover has scrolled away.
    func followsDetailCover(_ shape: DetailCoverShape = .square, scroll: DetailBarScroll) -> some View {
        modifier(DetailCoverFollowing(shape: shape, scroll: scroll))
    }
}

private struct DetailCoverFollowing: ViewModifier {
    let shape: DetailCoverShape
    let scroll: DetailBarScroll
    @Environment(\.widePage) private var widePage
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) {
                [shape, isPhoneLandscape, isWide = widePage != nil] geometry in
                !isWide
                    && shape.hasLeft(
                        scrolled: geometry.contentOffset.y + geometry.contentInsets.top,
                        pageWidth: geometry.containerSize.width, isSideways: isPhoneLandscape)
            } action: { _, hasLeft in
                scroll.coverHasLeft = hasLeft
            }
    }
}

private struct DetailBarItems<Cover: View, Buttons: ToolbarContent>: ViewModifier {
    let bar: DetailBar<Cover>
    let scroll: DetailBarScroll
    let buttons: Buttons
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.widePage) private var widePage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let showsBar = scroll.coverHasLeft
        content
            .background(alignment: .top) {
                if widePage == nil {
                    // Behind the page, which covers it until its own ground has scrolled away.
                    ArtworkBarGround(covers: bar.covers, item: bar.item, openedFrom: bar.openedFrom)
                        .frame(height: ArtworkBarGround.height)
                        .ignoresSafeArea()
                }
            }
            .background(Color(.systemBackground))
            .overlay(alignment: .top) {
                if showsBar {
                    // Before the page: what scrolled under the bar was seen through the name in it.
                    DetailBarStrip(covers: bar.covers, item: bar.item, openedFrom: bar.openedFrom)
                        .transition(.opacity)
                }
            }
            .navigationTitle(bar.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            // The tablet's tab bar stands where the title would (`hiddenNavigationTitle`).
            .toolbar(removing: usesTabletLayout ? .title : nil)
            .toolbar {
                if !usesTabletLayout {
                    ToolbarItem(placement: .principal) {
                        DetailBarTitle(title: bar.title, shape: bar.shape, isShown: showsBar) { bar.cover }
                    }
                }
                if showsBar {
                    ToolbarItem(placement: .topBarTrailing) {
                        DetailBarPlayButton(
                            title: bar.title, isList: bar.isPlaying, canPlay: bar.canPlay, play: bar.play)
                    }
                    // Play is a button of its own; the ones beside it share a piece of glass.
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
                buttons
            }
            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: showsBar)
    }
}

/// The ground once more, over what has scrolled under the bar, and gone a little below the bar. It is the same picture in
/// the same place as the one behind the page, so no edge shows where it ends.
private struct DetailBarStrip: View {
    let covers: [URL]?
    let item: String?
    let openedFrom: URL?

    private static let fade: CGFloat = 14

    var body: some View {
        Color.clear
            .frame(height: Self.fade)
            .background {
                Color(.systemBackground)
                    .overlay(alignment: .top) {
                        ArtworkBarGround(covers: covers, item: item, openedFrom: openedFrom)
                            .frame(height: ArtworkBarGround.height)
                    }
                    .mask {
                        VStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: Self.fade)
                        }
                    }
                    .ignoresSafeArea(edges: .top)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct DetailBarTitle<Cover: View>: View {
    let title: String
    let shape: DetailCoverShape
    let isShown: Bool
    @ViewBuilder let cover: Cover

    var body: some View {
        HStack(spacing: 9) {
            if isShown {
                Group {
                    switch shape {
                    case .square: cover.clipShape(.rect(cornerRadius: SongbirdRadius.chip, style: .continuous))
                    case .round: cover.clipShape(.circle)
                    }
                }
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        // The bar doesn't grow with the text.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        // From the back button on, however short the name is: the bar gives a title the width it asks for, up to all
        // there is, and puts a narrower one in the middle.
        .frame(minWidth: 0, idealWidth: 1_000, maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .transition(.opacity)
    }
}

/// Play in the bar, and Pause while this page's list is what plays. A paused list goes on where it was.
private struct DetailBarPlayButton: View {
    let title: String
    let isList: @MainActor (QueueContext) -> Bool
    let canPlay: Bool
    let play: @MainActor (Int?, Bool) -> Void
    @Environment(PlayerController.self) private var player: PlayerController?

    private var isCurrent: Bool {
        guard let queue = player?.queue, let context = queue.context else { return false }
        // Autoplay goes on after the last song, and is no longer this list.
        return isList(context) && queue.current.map { $0.origin != .autoplay } == true
    }

    var body: some View {
        let isCurrent = isCurrent
        let isPlaying = isCurrent && player?.isPlaying == true
        Button {
            if isCurrent { player?.togglePlayPause() } else { play(nil, false) }
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(SongbirdColor.onAccent)
                .accessibilityHidden(true)
        }
        .buttonStyle(.glassProminent)
        .tint(SongbirdColor.accent)
        .disabled(!canPlay && !isCurrent)
        .accessibilityLabel(isPlaying ? String(localized: "Pause") : String(localized: "Play \(title)"))
    }
}
