import DesignSystem
import Player
import SongbirdModels
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// The launch-configured mix controls, or a silent fixture's local state.
    @Entry var lyricsKaraokeControls: KaraokeControlsState?
}

/// The microphone in the player's output row; its mixer lives above the transport in the same panel.
struct KaraokeMicrophoneButton: View {
    let controls: KaraokeControlsState
    let foreground: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            controls.tapMicrophone()
        } label: {
            ZStack {
                if controls.isLoading {
                    LoadingDots(size: .mini, color: foreground)
                        .scaleEffect(1.7)
                } else if controls.showsFailure {
                    Image(systemName: "exclamationmark")
                } else {
                    KaraokeGlyph()
                }
            }
            .font(.body)
            // A press only opens the mixer; the mic bounced on each one, which read as the button moving.
            // A failure still wiggles it.
            .symbolEffect(.wiggle, options: .nonRepeating, value: controls.failureFeedback)
            .symbolEffectsRemoved(reduceMotion)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 44, height: 44)
            .background(foreground.opacity(controls.isOn ? 0.18 : 0), in: .circle)
            .contentShape(.rect)
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .foregroundStyle(foreground)
        .background { KaraokeOutsideTapMonitor(controls: controls, observesTaps: false) }
        .overlay { KaraokeOfferFlash(isOffering: controls.offersPreviousMix) }
        .highPriorityGesture(LongPressGesture().onEnded { _ in controls.holdMicrophone() })
        .accessibilityLabel("Karaoke")
        .accessibilityValue(controls.isOn ? String(localized: "On") : String(localized: "Off"))
        .accessibilityHint(
            controls.showsFailure
                ? KaraokeFailureNote.spoken(needsConnection: controls.failureNeedsConnection)
                : controls.isOn
                    ? String(localized: "Touch and hold to turn karaoke off") : String(localized: "Opens the mixer")
        )
        .accessibilityAddTraits(controls.isOn ? .isSelected : [])
        .accessibilityAction(named: "Turn karaoke off") { if controls.isOn { controls.holdMicrophone() } }
        .alignmentGuide(.karaokeMicrophone) { $0[HorizontalAlignment.center] }
    }
}

/// Beside the microphone when karaoke couldn't run: why, and what to do about it.
struct KaraokeFailureNote: View {
    let needsConnection: Bool
    let foreground: Color

    static func title(needsConnection: Bool) -> String {
        needsConnection
            ? String(localized: "Karaoke needs the whole song") : String(localized: "Couldn't play karaoke")
    }

    static func detail(needsConnection: Bool) -> String {
        needsConnection
            ? String(localized: "Download it, or try again once you're online")
            : String(localized: "Try again, or download karaoke again in Settings")
    }

    static func spoken(needsConnection: Bool) -> String {
        "\(title(needsConnection: needsConnection)). \(detail(needsConnection: needsConnection))."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Self.title(needsConnection: needsConnection))
                .font(.subheadline.weight(.semibold))
            Text(Self.detail(needsConnection: needsConnection))
                .font(.caption)
                .opacity(0.7)
        }
        .foregroundStyle(foreground)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: SongbirdRadius.card))
        .accessibilityHidden(true)
    }
}

/// Keeps panel feedback and outside taps independent of lyric buttons and their visibility.
struct KaraokePanelControls: ViewModifier {
    let foreground: Color
    var showsNote = true

    @Environment(\.lyricsKaraokeControls) private var controls

    func body(content: Content) -> some View {
        if let controls, controls.isOffered {
            content
                .background { KaraokeOutsideTapMonitor(controls: controls) }
                .sensoryFeedback(.selection, trigger: controls.toggleFeedback)
                .sensoryFeedback(.error, trigger: controls.failureFeedback)
                .modifier(KaraokePanelNote(foreground: foreground, isEnabled: showsNote))
                .onChange(of: controls.failureFeedback) {
                    let message = KaraokeFailureNote.spoken(needsConnection: controls.failureNeedsConnection)
                    AccessibilityNotification.Announcement(message).post()
                }
                .onChange(of: controls.modelState, initial: true) { controls.modelStateDidChange() }
                .onDisappear { controls.hideSliders() }
        } else {
            content
        }
    }
}

/// Aligns the temporary note with the microphone without measuring the resizing panel.
struct KaraokePanelNote: ViewModifier {
    let foreground: Color
    var isEnabled = true
    var isAbove = true
    var microphoneFraction: CGFloat = 1 / 3

    @Environment(\.lyricsKaraokeControls) private var controls

    func body(content: Content) -> some View {
        content.overlay(alignment: Alignment(horizontal: .karaokeMicrophone, vertical: isAbove ? .top : .bottom)) {
            if isEnabled, let controls, controls.showsFailure {
                KaraokeFailureNote(needsConnection: controls.failureNeedsConnection, foreground: foreground)
                    .frame(maxWidth: 280)
                    .alignmentGuide(.karaokeMicrophone) { $0.width * microphoneFraction }
                    .alignmentGuide(isAbove ? .top : .bottom) { isAbove ? $0[.bottom] + 8 : $0[.top] - 8 }
                    .transition(.opacity)
            }
        }
    }
}

/// Warms the model when lyrics appear, including the empty-lyrics presentation.
struct KaraokeLyricsControls: ViewModifier {
    @Environment(\.lyricsKaraokeControls) private var controls
    @Environment(\.lyricsAreOnStage) private var lyricsAreOnStage

    func body(content: Content) -> some View {
        content
            .onChange(of: lyricsAreOnStage, initial: true) { _, isOnStage in
                if isOnStage { controls?.lyricsDidAppear() } else { controls?.hideSliders() }
            }
            .onDisappear { controls?.hideSliders() }
    }
}

extension HorizontalAlignment {
    static let karaokeMicrophone = HorizontalAlignment(KaraokeMicrophoneAlignment.self)
}

private enum KaraokeMicrophoneAlignment: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { context[HorizontalAlignment.center] }
}

/// All model stems, with labels under the faders, inside the player's glass panel.
struct KaraokeSliderStack: View {
    let controls: KaraokeControlsState
    let foreground: Color
    var bottomPadding: CGFloat = 20

    var body: some View {
        let stems = controls.stems
        let count = stems.count
        let width = KaraokeStemSlider.width(count: count)
        VStack(spacing: 2) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(0..<count, id: \.self) { index in
                    VStack(spacing: 6) {
                        KaraokeStemSlider(stem: stems[index], controls: controls, foreground: foreground, width: width)
                        Text(stems[index].title)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(foreground.opacity(0.85))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityHidden(true)
                    }
                    .frame(minWidth: 44, maxWidth: .infinity)
                }
            }
            KaraokeStaysOnButton(controls: controls, foreground: foreground)
        }
        .padding(.bottom, bottomPadding)
    }
}

/// Under the faders: whether karaoke goes on with the songs to come, or ends with this one.
private struct KaraokeStaysOnButton: View {
    let controls: KaraokeControlsState
    let foreground: Color

    var body: some View {
        Button {
            controls.setStaysOn(!controls.staysOn)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: controls.staysOn ? "checkmark.circle.fill" : "circle")
                    .font(.body.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
                Text("Keep on for every song")
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
            }
            .foregroundStyle(foreground.opacity(controls.staysOn ? 1 : 0.85))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(controls.staysOn ? String(localized: "On") : String(localized: "Off"))
    }
}

/// The phone's mixer: its own glass card just above the player's panel. The panel never changes
/// size for it; the card only fades and slides, so nothing under the thumb moves when the mic is pressed.
struct KaraokeMixerCard: View {
    let controls: KaraokeControlsState
    let foreground: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBuilt = false

    var body: some View {
        ZStack {
            // Made when it is first asked for: its glass and its faders would otherwise be part of every opening of the
            // player, out of sight. The note about karaoke that couldn't start sits on the card's upper edge, so it
            // needs the card as well.
            if isBuilt || controls.showsSliders || controls.showsFailure {
                card
                    .transition(.identity)
                    // It is there out of sight first, and comes in from that.
                    .onAppear { isBuilt = true }
            } else {
                Color.clear.frame(height: 1)
            }
        }
    }

    private var card: some View {
        let isShown = isBuilt && controls.showsSliders
        return KaraokeSliderStack(controls: controls, foreground: foreground, bottomPadding: 4)
            .padding(.top, 14)
            .padding(.horizontal, 8)
            .foregroundStyle(foreground)
            .glassEffect(.regular.tint(foreground.opacity(0.06)), in: .rect(cornerRadius: SongbirdRadius.panel))
            // Touches on the card count as inside the mixer, so they don't close it.
            .background { KaraokeOutsideTapMonitor(controls: controls, observesTaps: false) }
            .fixedSize(horizontal: false, vertical: true)
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown || reduceMotion ? 0 : 20)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
            .animation(
                reduceMotion ? SongbirdMotion.quickOut : .spring(response: 0.34, dampingFraction: 0.9), value: isShown)
    }
}

/// The mixer on the player's page: over the lower edge of the lyrics, with the button that opened it still in reach
/// below.
struct NowPlayingStageMixer: View {
    let controls: KaraokeControlsState
    let foreground: Color
    let pane: CGRect
    let geometry: NowPlayingStageGeometry

    var body: some View {
        KaraokeMixerCard(controls: controls, foreground: foreground)
            .frame(maxWidth: 420)
            .modifier(KaraokePanelControls(foreground: foreground))
            .frame(width: pane.width + 16, height: max(1, pane.maxY - 8), alignment: .bottom)
            .offset(x: pane.midX - geometry.size.width / 2)
    }
}

/// After a song change, the mic flashes a light color four times to offer the previous song's mix again.
private struct KaraokeOfferFlash: View {
    let isOffering: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isLit = false

    var body: some View {
        Circle()
            .fill(.white.opacity(isLit ? 0.55 : 0))
            .frame(width: 44, height: 44)
            .allowsHitTesting(false)
            .task(id: isOffering) {
                guard isOffering else {
                    isLit = false
                    return
                }
                for _ in 0..<4 where !Task.isCancelled {
                    withAnimation(.easeInOut(duration: reduceMotion ? 0.01 : 0.35)) { isLit = true }
                    do { try await Task.sleep(for: .milliseconds(380)) } catch { break }
                    withAnimation(.easeInOut(duration: reduceMotion ? 0.01 : 0.35)) { isLit = false }
                    do { try await Task.sleep(for: .milliseconds(380)) } catch { break }
                }
            }
    }
}

/// At the top of the lyrics while playback waits for the vocals at the playhead to be split (after a seek or a lyric
/// tap).
struct KaraokeSplittingIndicator: View {
    let foreground: Color

    @Environment(\.lyricsKaraokeControls) private var controls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isShown: Bool { controls?.isSplitting ?? false }

    var body: some View {
        ZStack {
            // Built only while it shows: merely faded out, its dots went on moving and had the whole lyrics page
            // looked through again for every frame of the display.
            if isShown {
                note.transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : -8)))
            }
        }
        .animation(SongbirdMotion.quickOut, value: isShown)
    }

    private var note: some View {
        HStack(spacing: 6) {
            LoadingDots(size: .mini, color: foreground)
            Text("Splitting vocals")
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct KaraokeStemSlider: View {
    static let fullHeight: CGFloat = 96

    /// Six stems keep a 44-point touch target around a narrower visual track.
    static func width(count: Int) -> CGFloat { count > 4 ? 40 : 52 }

    let stem: KaraokeStem
    let controls: KaraokeControlsState
    let foreground: Color
    var width: CGFloat = 52

    @Environment(\.reportsControlHold) private var reportsControlHold
    @GestureState private var isTouching = false

    var body: some View {
        let height = Self.fullHeight
        let fill = height * CGFloat(controls.level(for: stem))
        ZStack(alignment: .bottom) {
            // Apple Music's look: a white level, with the glyph turning dark where the level covers it.
            Rectangle()
                .fill(.white.opacity(0.92))
                .frame(height: fill)
            glyph.foregroundStyle(foreground)
            glyph.foregroundStyle(Color.black.dimmed(0.55))
                .mask(alignment: .bottom) { Rectangle().frame(height: fill) }
        }
        .frame(width: width, height: height, alignment: .bottom)
        // The faders draw inside the player's glass surface.
        .background(foreground.opacity(0.1))
        .clipShape(.rect(cornerRadius: SongbirdRadius.card))
        .frame(minWidth: 44)
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isTouching) { _, isTouching, _ in isTouching = true }
                .onChanged { value in
                    controls.beginTouch()
                    setLevel(at: value.location.y)
                }
                .onEnded { value in
                    setLevel(at: value.location.y)
                    controls.endTouch()
                }
        )
        .onChange(of: isTouching) {
            reportsControlHold(isTouching)
            if !isTouching { controls.endTouch() }
        }
        .onDisappear {
            reportsControlHold(false)
            controls.endTouch()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stem.title)
        .accessibilityValue(Double(controls.level(for: stem)).formatted(.percent.precision(.fractionLength(0))))
        .accessibilityHint("Swipe up or down to adjust")
        .accessibilityAdjustableAction { direction in
            controls.beginTouch()
            switch direction {
            case .increment: controls.setLevel(controls.level(for: stem) + 0.1, for: stem)
            case .decrement: controls.setLevel(controls.level(for: stem) - 0.1, for: stem)
            @unknown default: break
            }
            controls.endTouch()
        }
    }

    private var glyph: some View {
        Group {
            if stem == .vocals { KaraokeGlyph() } else { Image(systemName: stem.symbol) }
        }
        .font(.system(size: 22, weight: .semibold))
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }

    private func setLevel(at position: CGFloat) {
        controls.setLevel(KaraokeControlsState.level(at: Double(position), height: Double(Self.fullHeight)), for: stem)
    }
}

/// Apple Music Sing's glyph, which isn't a public symbol: `music.mic` without its cord, with three sparkles.
struct KaraokeGlyph: View {
    var body: some View {
        Image(systemName: "music.mic")
            .mask { WithoutCord().fill(style: FillStyle(eoFill: true)) }
            .overlay {
                KaraokeSparkles {
                    ForEach(0..<3) { _ in
                        Image(systemName: "sparkle").resizable().scaledToFit()
                    }
                }
            }
    }
}

private struct KaraokeSparkles: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, subview) in subviews.enumerated() {
            let position: (x: CGFloat, y: CGFloat, side: CGFloat)
            switch index {
            case 0: position = (0.13, 0.30, 0.30)
            case 1: position = (0.80, 0.66, 0.40)
            default: position = (0.50, 0.88, 0.26)
            }
            let side = bounds.width * position.side
            subview.place(
                at: CGPoint(x: bounds.minX + bounds.width * position.x, y: bounds.minY + bounds.height * position.y),
                anchor: .center,
                proposal: ProposedViewSize(width: side, height: side)
            )
        }
    }
}

/// The symbol's bounds minus `music.mic`'s cord, the stroke from the handle's right edge down to the bottom
/// (measured from the symbol's pixels).
private struct WithoutCord: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        }
        var path = Path(rect)
        path.addLines([point(0.60, 0.545), point(0.60, 1), point(0.452, 1), point(0.452, 0.693)])
        path.closeSubpath()
        return path
    }
}

extension KaraokeStem {
    fileprivate var symbol: String {
        switch self {
        case .vocals: "music.mic"
        case .drums: "metronome"
        // Bass had the guitars icon, which read as the guitar; six sources give guitar its own.
        case .bass: "waveform"
        case .other: "music.quarternote.3"
        case .guitar: "guitars"
        case .piano: "pianokeys"
        }
    }

    fileprivate var title: String {
        switch self {
        case .vocals: String(localized: "Vocals")
        case .drums: String(localized: "Drums")
        case .bass: String(localized: "Bass")
        case .other: String(localized: "Other")
        case .guitar: String(localized: "Guitar")
        case .piano: String(localized: "Piano")
        }
    }
}

/// Observes outside taps without taking scrolling or lyric seeking away from the stage.
private struct KaraokeOutsideTapMonitor: UIViewRepresentable {
    let controls: KaraokeControlsState
    var observesTaps = true

    func makeUIView(context: Context) -> KaraokeTapRegion {
        KaraokeTapRegion(controls: controls, observesTaps: observesTaps)
    }
    func updateUIView(_ view: KaraokeTapRegion, context: Context) { view.controls = controls }

    final class KaraokeTapRegion: UIView, UIGestureRecognizerDelegate {
        // UIKit's main thread owns these weak regions; only touch handlers read their live bounds.
        private static let regions = NSHashTable<KaraokeTapRegion>.weakObjects()
        var controls: KaraokeControlsState
        private let observesTaps: Bool
        private weak var observedWindow: UIWindow?
        private lazy var outsideTap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside))

        init(controls: KaraokeControlsState, observesTaps: Bool) {
            self.controls = controls
            self.observesTaps = observesTaps
            super.init(frame: .zero)
            Self.regions.add(self)
            isUserInteractionEnabled = false
            outsideTap.cancelsTouchesInView = false
            outsideTap.delegate = self
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            observedWindow?.removeGestureRecognizer(outsideTap)
            observedWindow = window
            if observesTaps { window?.addGestureRecognizer(outsideTap) }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard controls.showsSliders else { return false }
            // On iPad the output row and transport occupy separate parts of the screen.
            return !Self.regions.allObjects.contains { region in
                region.controls === controls && region.window === window
                    && !region.isHidden && region.alpha > 0
                    && region.bounds.contains(touch.location(in: region))
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }

        @objc private func tappedOutside() { controls.hideSliders() }
    }
}

#Preview("Karaoke · Four stems") {
    KaraokePanelPreview(sourceCount: 4)
}

#Preview("Karaoke · Six stems") {
    KaraokePanelPreview(sourceCount: 6)
}

private struct KaraokePanelPreview: View {
    @State private var controls: KaraokeControlsState

    init(sourceCount: Int) {
        _controls = State(initialValue: KaraokeControlsState(modelAvailable: true, sourceCount: sourceCount))
    }

    var body: some View {
        VStack {
            Spacer()
            NowPlayingControls(
                playbackID: nil, position: 58, duration: 214, quality: nil,
                isPlaying: true, canGoNext: true, showsLyrics: true, showsQueue: false,
                nextTrack: nil, context: nil, sleepTimer: nil, palette: nil,
                onSeek: { _ in }, onPrevious: {}, onTogglePlayPause: {}, onNext: {},
                onToggleLyrics: {}, onToggleQueue: {}, onSleepTimer: {},
                track: PlayableTrack(id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren")
            )
        }
        .padding(16)
        .frame(width: 390, height: 440)
        .background(ArtworkPalette.nowPlayingFallback.background)
        .environment(\.lyricsKaraokeControls, controls)
        .preferredColorScheme(.dark)
        .task {
            controls.tapMicrophone()
            controls.setLevel(0.4, for: .vocals)
            controls.setLevel(0.55, for: .drums)
            controls.beginTouch()
        }
    }
}
