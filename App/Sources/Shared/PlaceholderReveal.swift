import SwiftUI

/// What a row inside a placeholder reveal needs to know to take its turn.
struct PlaceholderRevealContext: Equatable {
    var stage = PlaceholderRevealStage.settled
    /// True inside the placeholder, whose rows fade out instead of in.
    var isPlaceholder = false
    var reduceMotion = false

    var isShown: Bool { isPlaceholder ? stage == .waiting : stage != .waiting }

    func animation(slot: Int) -> Animation? {
        guard stage == .revealing else { return nil }
        let timing = PlaceholderRevealTiming.standard
        if reduceMotion { return .easeInOut(duration: timing.fadeDuration) }
        return .smooth(duration: timing.rowDuration).delay(timing.delay(slot: slot, reduceMotion: false))
    }
}

private struct PlaceholderRevealKey: EnvironmentKey {
    static let defaultValue = PlaceholderRevealContext()
}

extension EnvironmentValues {
    var placeholderReveal: PlaceholderRevealContext {
        get { self[PlaceholderRevealKey.self] }
        set { self[PlaceholderRevealKey.self] = newValue }
    }
}

/// Hands a loading placeholder over to the content that replaces it. Rows on both sides mark
/// their place with `revealSlot(_:)`; each content row fades in and rises into its slot as the
/// placeholder row there fades out, top to bottom. Content that was already cached just appears.
struct PlaceholderReveal<Content: View, Placeholder: View>: View {
    let isPlaceholder: Bool
    var alignment: HorizontalAlignment
    var spacing: CGFloat?
    let content: Content
    let placeholder: Placeholder
    @State private var stage: PlaceholderRevealStage
    @Environment(\.placeholderReveal) private var inherited
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        isPlaceholder: Bool, alignment: HorizontalAlignment = .center, spacing: CGFloat? = 0,
        @ViewBuilder content: () -> Content, @ViewBuilder placeholder: () -> Placeholder
    ) {
        self.isPlaceholder = isPlaceholder
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
        self.placeholder = placeholder()
        _stage = State(initialValue: isPlaceholder ? .waiting : .settled)
    }

    private var frameAlignment: Alignment { Alignment(horizontal: alignment, vertical: .top) }

    var body: some View {
        ZStack(alignment: frameAlignment) {
            if stage != .settled {
                VStack(alignment: alignment, spacing: 0) { placeholder }
                    .frame(maxWidth: .infinity, alignment: frameAlignment)
                    .fixedSize(horizontal: false, vertical: true)
                    // Once content arrives the page takes its height, and the fading placeholder overhangs it.
                    .frame(height: stage == .revealing ? 0 : nil, alignment: .top)
                    .environment(
                        \.placeholderReveal,
                        PlaceholderRevealContext(stage: stage, isPlaceholder: true, reduceMotion: reduceMotion)
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(stage != .waiting)
                    .transition(.opacity)
            }
            VStack(alignment: alignment, spacing: spacing) { content }
                .frame(maxWidth: .infinity, alignment: frameAlignment)
                // A settled reveal steps aside, so a placeholder drawn from real rows still fades as one.
                .environment(
                    \.placeholderReveal,
                    stage == .settled ? inherited : PlaceholderRevealContext(stage: stage, reduceMotion: reduceMotion))
        }
        .modifier(PlaceholderRevealTracking(isPlaceholder: isPlaceholder, stage: $stage, animatesLayout: true))
    }
}

extension View {
    /// Marks row `slot` of content replacing a placeholder, or of the placeholder itself.
    func revealSlot(_ slot: Int) -> some View {
        modifier(PlaceholderRevealSlot(slot: slot))
    }

    /// Also draws `placeholder` in this view's place until it has taken over: for a list, whose
    /// skeleton row can't stay behind the rows that replace it, or for artwork, which fades without rising.
    func revealSlot<Placeholder: View>(_ slot: Int, over placeholder: Placeholder?, rises: Bool = true) -> some View {
        modifier(PlaceholderRevealSlot(slot: slot, rises: rises))
            .modifier(PlaceholderRevealBackdrop(slot: slot, placeholder: placeholder))
    }

    /// Tracks a placeholder-to-content swap for rows that can't share a `PlaceholderReveal`, such as a list's.
    func placeholderReveal(isPlaceholder: Bool) -> some View {
        modifier(PlaceholderRevealRows(isPlaceholder: isPlaceholder))
    }
}

private struct PlaceholderRevealSlot: ViewModifier {
    let slot: Int
    var rises = true
    @Environment(\.placeholderReveal) private var reveal

    func body(content: Content) -> some View {
        let isShown = reveal.isShown
        let risesNow = rises && !isShown && !reveal.isPlaceholder
        content
            .opacity(isShown ? 1 : 0)
            .offset(y: risesNow ? PlaceholderRevealTiming.standard.rise(reduceMotion: reveal.reduceMotion) : 0)
            .animation(reveal.animation(slot: slot), value: isShown)
    }
}

private struct PlaceholderRevealBackdrop<Placeholder: View>: ViewModifier {
    let slot: Int
    let placeholder: Placeholder?
    @Environment(\.placeholderReveal) private var reveal

    func body(content: Content) -> some View {
        content.background(alignment: .top) {
            if reveal.stage != .settled, let placeholder {
                placeholder
                    .modifier(PlaceholderRevealSlot(slot: slot))
                    .environment(
                        \.placeholderReveal,
                        PlaceholderRevealContext(
                            stage: reveal.stage, isPlaceholder: true, reduceMotion: reveal.reduceMotion)
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct PlaceholderRevealRows: ViewModifier {
    let isPlaceholder: Bool
    @State private var stage: PlaceholderRevealStage
    @Environment(\.placeholderReveal) private var inherited
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(isPlaceholder: Bool) {
        self.isPlaceholder = isPlaceholder
        _stage = State(initialValue: isPlaceholder ? .waiting : .settled)
    }

    func body(content: Content) -> some View {
        content
            .environment(
                \.placeholderReveal,
                stage == .settled ? inherited : PlaceholderRevealContext(stage: stage, reduceMotion: reduceMotion)
            )
            .modifier(PlaceholderRevealTracking(isPlaceholder: isPlaceholder, stage: $stage, animatesLayout: false))
    }
}

/// Moves a reveal through its stages as the placeholder comes and goes.
private struct PlaceholderRevealTracking: ViewModifier {
    let isPlaceholder: Bool
    @Binding var stage: PlaceholderRevealStage
    let animatesLayout: Bool
    @State private var placeholderSince = Date.now
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .onChange(of: isPlaceholder) {
                let timing = PlaceholderRevealTiming.standard
                if isPlaceholder, stage != .waiting { placeholderSince = .now }
                let next = timing.stage(
                    after: stage, isPlaceholder: isPlaceholder, shownFor: Date.now.timeIntervalSince(placeholderSince))
                guard next != stage else { return }
                // A cached swap stays instant; otherwise the page eases to its new height.
                let animates = animatesLayout && !reduceMotion && next != .settled
                withAnimation(animates ? .smooth(duration: timing.rowDuration) : nil) { stage = next }
            }
            .task(id: stage) {
                guard stage == .revealing else { return }
                try? await Task.sleep(
                    for: .seconds(PlaceholderRevealTiming.standard.settleDelay(reduceMotion: reduceMotion)))
                guard !Task.isCancelled else { return }
                stage = .settled
            }
    }
}
