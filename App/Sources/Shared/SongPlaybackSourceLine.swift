import Foundation

// Native tests share the touch classifier below without compiling the iOS view.
#if os(iOS)
import SongbirdModels
import DesignSystem
import Player
import ServerKit
import SwiftUI

/// The serving route and delivered quality in the Now Playing scrubber's center label, or one of the two where each has
/// a place of its own.
struct SongPlaybackSourceLine: View {
    enum Part {
        case markAndQuality, mark, quality
    }

    let track: PlayableTrack
    /// Set by a tap, which not every place that shows the line can take itself: opens the places the song can play
    /// from, or its details where there is nothing to choose.
    @Binding var isPressed: Bool
    var quality: AudioQuality? = nil
    var color: Color = .primary
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.lyricsArtworkPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.reportsControlHold) private var reportsControlHold
    /// The pill as drawn, kept by the panel: the scrubber is rebuilt for every song, which threw the pill away before
    /// it could change. Nil keeps it here, for a scrubber on its own.
    var state: SongPlaybackPillState? = nil
    var part = Part.markAndQuality
    @State private var ownState = SongPlaybackPillState()
    @State private var showsPlaces = false
    @State private var showsDetails = false
    /// The list of places closes first: nothing opens from under a popover that is still there.
    @State private var detailsFollow = false

    private var pillState: SongPlaybackPillState { state ?? ownState }
    private typealias Pill = SongPlaybackPillState.Pill

    private var facts: ItemFacts? { factsStore?.facts(for: track.id) }
    private var playback: PlaybackFacts? { factsStore?.playback(for: track.id) }
    private var source: ItemFactsSource? { factsStore?.source(for: facts, playback: playback, itemId: track.id) }
    /// What the copy on this iPhone holds, when the song plays from one. The server knows nothing of such a play.
    private var sound: AudioQuality? {
        player?.currentTrack?.id == track.id ? player?.streamFormat?.sound : nil
    }

    /// The current song's pill once its quality is known. A streamed song whose serving route the server hasn't
    /// reported names its catalog service as a stand-in: the route can take seconds, and the label sat empty for as
    /// long.
    private var current: Pill? {
        guard let source else { return nil }
        let isKnown = playback?.delivered != nil || sound != nil
        if source.showsPlaybackSource, isKnown || quality != nil {
            return Pill(trackID: track.id, source: source, text: metadata(source), isFinal: isKnown)
        }
        guard source.isExternal, playback == nil || source.isDeliveryUnknown, let provider = source.provider else {
            return nil
        }
        return Pill(
            trackID: track.id, source: source, text: metadata(source, standIn: sound == nil ? provider.name : nil),
            isFinal: isKnown)
    }

    private var choosesPlace: Bool {
        part != .quality && SourcePicker.isOffered(for: track.id, factsStore: factsStore, accounts: accounts)
    }

    /// The chosen source is on its way.
    private var isChanging: Bool {
        SourcePicker.shared.saving == track.id
            || player?.currentTrack?.id == track.id && player?.isChangingSource == true
    }

    private func open() {
        if choosesPlace { showsPlaces = true } else { showsDetails = true }
    }

    var body: some View {
        ZStack {
            // A player that has just opened shows what is known from its first frame on.
            if let shown = pillState.shown ?? current {
                pill(shown)
                    .opacity(pillState.isStale ? 0.35 : 1)
                    .id(identity(of: shown))
                    .transition(.opacity)
            }
        }
        .task(id: current) { await present(current) }
        .popover(isPresented: $showsPlaces, arrowEdge: .bottom) {
            PlayFromList(track: track) { detailsFollow = true }
                // The controls left after a few quiet seconds, and the list hung in the air.
                .onAppear { reportsControlHold(true) }
                .onDisappear {
                    reportsControlHold(false)
                    if detailsFollow { showsDetails = true }
                    detailsFollow = false
                }
        }
        .sheet(isPresented: $showsDetails) { SongDetailsSheet(song: LibraryTrack(track: track), style: .nowPlaying) }
        .onChange(of: isPressed) {
            guard isPressed else { return }
            isPressed = false
            open()
        }
        .onChange(of: factsStore?.generation) { close() }
        .onChange(of: track.id) { close() }
    }

    private func close() {
        detailsFollow = false
        showsPlaces = false
        showsDetails = false
    }

    /// A mark on its own stays as it is from one song of a service to the next.
    private func identity(of pill: Pill) -> Pill {
        part == .mark ? Pill(trackID: "", source: pill.source, text: "", isFinal: true) : pill
    }

    private func pill(_ pill: Pill) -> some View {
        let markSize: CGFloat = part == .mark ? 26 : 20
        return HStack(spacing: 5) {
            if part != .quality {
                mark(of: pill, size: markSize)
                    .overlay {
                        if isChanging {
                            // Round the corners of the logo, which are farther out than its sides.
                            WaitingArc()
                                .foregroundStyle(color)
                                .padding(-0.24 * markSize)
                                .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isChanging)
            }
            // An empty text would still take the gap before it and push the mark out of the middle.
            if part != .mark, !pill.text.isEmpty {
                Text(pill.text)
                    .font(.caption2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(color.opacity(0.85))
        .padding(.horizontal, part == .mark ? 9 : 0)
        .padding(.vertical, 15)
        .contentShape(.rect)
        .padding(.vertical, -15)
        .accessibilityElement(children: .ignore)
        // The mark says both, and so does the playing position.
        .accessibilityHidden(part == .quality)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(accessibilityLabel(pill.source))
        .accessibilityHint(choosesPlace ? Text("Choose where this song plays from") : Text("Show song details"))
        .accessibilityAction { open() }
    }

    @ViewBuilder
    private func mark(of pill: Pill, size: CGFloat) -> some View {
        if let provider = pill.source.provider {
            SongProviderIcon(
                provider: provider, size: size,
                style: .nowPlaying(
                    tint: palette?.background ?? ArtworkPalette.nowPlayingFallback.background, ink: color)
            )
        } else {
            Image(systemName: "arrow.down.to.line")
                .font(.system(size: part == .mark ? 14 : 9, weight: .bold))
                .frame(width: part == .mark ? size : 14, height: part == .mark ? size : 14)
                .background(color.opacity(0.14), in: .rect(cornerRadius: SongbirdRadius.mark))
                .accessibilityHidden(true)
        }
    }

    /// The pill stays in place. On a song change it dims at once, so it never claims the previous
    /// song's quality, and cross-fades once to the new song's delivered quality. What is known before the server
    /// reports that (a bare "FLAC", or only the service's name) is a stand-in: it shows only if the real answer
    /// takes longer than two seconds, so a skip never flickers through it. With no pill in its place yet, as when the
    /// player opens, there is nothing to flicker from, and it shows at once.
    private func present(_ next: Pill?) async {
        let state = pillState
        guard state.shown != nil else {
            state.shown = next
            state.isStale = false
            return
        }
        if let next, next.isFinal {
            guard state.shown != next || state.isStale else { return }
            withAnimation(reduceMotion ? nil : SongbirdMotion.quick) {
                state.shown = next
                state.isStale = false
            }
            return
        }
        let shownIsThisSong = state.shown?.trackID == track.id && !state.isStale
        if let next, shownIsThisSong {
            // Never step back from the delivered quality; a stand-in already showing follows quietly.
            if state.shown?.isFinal == false { state.shown = next }
            return
        }
        if state.shown != nil, !shownIsThisSong, !state.isStale {
            withAnimation(reduceMotion ? nil : SongbirdMotion.quickOut) { state.isStale = true }
        }
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        withAnimation(reduceMotion ? nil : SongbirdMotion.quick) {
            state.shown = next
            state.isStale = false
        }
    }

    /// The quality beside the service's icon; the icon already names the service.
    /// The name shows only when the quality isn't known, and not away from the icon, which is on the page by then.
    private func metadata(_ source: ItemFactsSource, standIn: String? = nil) -> String {
        let quality = standIn ?? compactQuality
        if part == .quality { return standIn == nil ? quality : "" }
        guard quality.isEmpty else { return quality }
        return source.provider?.name
            ?? (source.isExternal ? String(localized: "Kept on your server") : String(localized: "Your library"))
    }

    private var compactQuality: String {
        let audio = playback?.delivered
        let quality = sound ?? quality
        let format = audio?.format ?? audio?.codec ?? quality?.codec ?? track.container
        let depth = audio == nil ? quality?.bitDepth : audio?.bitDepth
        let rate = audio == nil ? quality?.sampleRate : audio?.sampleRate
        var text = format?.uppercased() ?? ""
        if let depth, depth > 0, let rate, rate > 0 {
            let kilohertz = (Double(rate) / 1_000)
                .formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
            text += " \(depth.formatted(.number.grouping(.never)))/\(kilohertz)"
        }
        return text
    }

    private func accessibilityLabel(_ source: ItemFactsSource) -> String {
        let quality = compactQuality
        let route: String
        if !source.isExternal {
            route = String(localized: "Playing from \(source.provider?.name ?? String(localized: "your library"))")
        } else if source.isDeliveryUnknown, let provider = source.provider {
            route = String(localized: "From \(provider.name)")
        } else if let provider = source.provider {
            route = String(localized: "Playing from \(provider.name)")
        } else {
            route = String(localized: "Playing from the copy kept on your server")
        }
        return quality.isEmpty ? route : "\(route), \(quality)"
    }
}

/// What the scrubber's center pill shows, kept across the scrubber's per-song rebuilds.
@MainActor
@Observable
final class SongPlaybackPillState {
    struct Pill: Hashable {
        let trackID: String
        let source: ItemFactsSource
        let text: String
        /// The server has reported what it delivers; before that the text is a stand-in.
        let isFinal: Bool
    }

    var shown: Pill?
    /// The shown pill belongs to the previous song; the playing one's quality isn't known yet.
    var isStale = false
}
#endif

struct NowPlayingScrubberTouch: Sendable {
    static let touchSlop: CGFloat = 16
    /// Downward travel, before any sideways movement, that hands the touch to the panel's swipe-to-hide.
    static let swipeSlop: CGFloat = 8
    static let labelReach: CGFloat = 15
    let startLocation: CGPoint
    private(set) var isScrubbing: Bool
    /// A downward swipe that started on the scrubber: it hides the panel and never seeks.
    private(set) var isPanelSwipe = false
    private(set) var maximumDistance: CGFloat = 0
    private var hasMovedSideways = false

    /// The bar's band reaches down over the label's upper half. A touch there is the label's: the bar swelled under it
    /// and pushed the label out from under the finger.
    init(startLocation: CGPoint, label: CGRect) {
        self.startLocation = startLocation
        isScrubbing = startLocation.y <= Self.touchSlop + 6 + 12 && !label.contains(startLocation)
    }

    mutating func update(translation: CGSize) {
        maximumDistance = max(maximumDistance, hypot(translation.width, translation.height))
        guard !isPanelSwipe else { return }
        hasMovedSideways = hasMovedSideways || abs(translation.width) > 4
        if !hasMovedSideways, translation.height > Self.swipeSlop, translation.height > abs(translation.width) {
            isPanelSwipe = true
            isScrubbing = false
            return
        }
        // Once a touch grabs the bar it stays a scrub, even if the finger returns to its start.
        isScrubbing = isScrubbing || hasMovedSideways
    }

    /// The label is a small target, so a tap counts a little above and below it too, except where that is the bar's.
    func pressesLabel(_ label: CGRect, endLocation: CGPoint) -> Bool {
        guard !label.isEmpty, maximumDistance < 4, !isScrubbing else { return false }
        let reach = label.insetBy(dx: 0, dy: -Self.labelReach)
        return reach.contains(startLocation) && reach.contains(endLocation)
    }
}
