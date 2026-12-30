import DesignSystem
import SwiftUI

struct WelcomeView: View {
    let onContinue: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 42

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            ScrollView {
                if standsUpright {
                    WelcomeLayout(
                        availableHeight: geometry.size.height + insets.top, topInset: insets.top,
                        overlap: WelcomeWall.overlap
                    ) {
                        WelcomeWall(shape: .top)
                        introduction
                            .onboardingWidth()
                    }
                } else {
                    introduction
                        .onboardingWidth()
                        .padding(.top, insets.top)
                        .padding(.vertical, isShort ? 0 : SongbirdSpacing.xl)
                        .frame(minHeight: geometry.size.height + insets.top)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // The covers reach the top of the screen, under the clock.
            .ignoresSafeArea(edges: .top)
        }
        .onboardingFoot(isShown: !buttonsFollowContent) { bottomControls }
        .background {
            if !standsUpright { WelcomeWall(shape: .around).ignoresSafeArea() }
        }
        // A phone on its side has no clock, and its words begin right there: the shade turned the name gray.
        .overlay(alignment: .top) { if !isPhoneLandscape { WelcomeShade() } }
        // The clock stands on dark covers in light mode too.
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onboardingPage()
        #if DEBUG
        .debugRouteLoaded("onboarding-welcome")
        #endif
    }

    /// A phone held upright has the covers above the words. On a phone on its side and on an iPad they lie all around.
    private var standsUpright: Bool { !isPhoneLandscape && !ThisDevice.isPad }

    /// A phone on its side is short: everything down to Get Started has to fit without scrolling.
    private var isShort: Bool { isPhoneLandscape && !dynamicTypeSize.isAccessibilitySize }

    private var introduction: some View {
        VStack(spacing: 0) {
            let layout =
                isShort
                ? AnyLayout(HStackLayout(spacing: SongbirdSpacing.m))
                : AnyLayout(VStackLayout(spacing: SongbirdSpacing.m))
            layout {
                OnboardingIcon(side: isShort ? 48 : 96)
                Text("Songbird")
                    .font(.system(size: isShort ? titleSize * 0.8 : titleSize, weight: .heavy))
                    // On a narrow phone with the largest text the name broke in two.
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .accessibilityAddTraits(.isHeader)
            }
            Text("Your music, from your own server, beautifully played.")
                .foregroundStyle(.onboardingSoft)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
                .padding(.horizontal, isShort ? 0 : SongbirdSpacing.xl)

            OnboardingBox {
                FeatureRow(symbol: "quote.bubble", text: "Word-by-word lyrics")
                FeatureRow(symbol: "server.rack", text: "Streams from your own server")
                FeatureRow(symbol: "arrow.down.circle", text: "Downloads for when you're offline")
            }
            .padding(.top, isShort ? SongbirdSpacing.m : SongbirdSpacing.xl)

            if buttonsFollowContent {
                bottomControls
                    .padding(.top, isShort ? SongbirdSpacing.m : SongbirdSpacing.xl)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, SongbirdSpacing.xxl)
    }

    private var buttonsFollowContent: Bool {
        OnboardingButtons.followContent(dynamicTypeSize, isPhoneLandscape: isPhoneLandscape)
    }

    private var bottomControls: some View {
        VStack(spacing: isShort ? 10 : 18) {
            OnboardingDots(current: 0)
            Button(action: onContinue) {
                Text("Get Started")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.onboarding)
        }
    }
}

/// The covers above, the words below. What room the words leave goes mostly to the covers, which fade out behind the
/// icon.
private struct WelcomeLayout: Layout {
    let availableHeight: CGFloat
    let topInset: CGFloat
    let overlap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 390
        let content = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(
            width: width, height: max(availableHeight, start(content.height) + content.height + SongbirdSpacing.l))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let contentProposal = ProposedViewSize(width: bounds.width, height: nil)
        let start = start(subviews[1].sizeThatFits(contentProposal).height)
        subviews[0].place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: start + overlap))
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + start), anchor: .topLeading, proposal: contentProposal)
    }

    /// Where the icon's upper edge is.
    private func start(_ contentHeight: CGFloat) -> CGFloat {
        let left = availableHeight - contentHeight - SongbirdSpacing.l
        return max(topInset + 72, min(left, availableHeight * 0.44))
    }
}

/// A tilted wall of covers: prints by one artist, so they look as if they came from one shelf.
private struct WelcomeWall: View {
    enum Shape {
        /// Along the top, fading out downward.
        case top
        /// All around, fading out toward the words in the middle.
        case around
    }

    /// How far the covers go on under the icon, already fading.
    static let overlap: CGFloat = 92

    let shape: Shape

    private static let prints = [
        "waves", "ivy", "winter-river", "fishing-village", "cranes", "eight-bridges", "folding-fans", "plum",
        "white-heron", "peonies", "suminoe", "morning-glories", "yoshino", "white-phoenix", "hydrangea", "late-autumn",
        "wisteria", "oxherd",
    ]

    var body: some View {
        GeometryReader { geometry in
            wall(geometry.size)
        }
        .clipped()
        .mask {
            switch shape {
            case .top:
                LinearGradient(
                    stops: [.init(color: .black, location: 0.45), .init(color: .clear, location: 1)],
                    startPoint: .top, endPoint: .bottom)
            case .around:
                EllipticalGradient(
                    stops: [.init(color: .clear, location: 0.44), .init(color: .black, location: 1)],
                    endRadiusFraction: 0.62
                )
                .scaleEffect(x: 1, y: 1.35)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func wall(_ size: CGSize) -> some View {
        let side: CGFloat = shape == .top ? 131 : 148
        let step = side + 12
        // Turned, the wall has to reach past every edge, by about a seventh of the edge beside it.
        let columns = Int((size.width + size.height * 0.15) / step) + 2
        let rows = Int((size.height + size.width * 0.15) / step) + 2
        return VStack(spacing: 12) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 12) {
                    // Five on from row to row, so that no print stands next to itself.
                    ForEach(0..<columns, id: \.self) { column in
                        Image(decorative: "Prints/\(Self.prints[(row * 5 + column) % Self.prints.count])")
                            .resizable()
                            .frame(width: side, height: side)
                            .clipShape(.rect(cornerRadius: SongbirdRadius.control))
                    }
                }
            }
        }
        .fixedSize()
        .rotationEffect(.degrees(-8))
        .frame(width: size.width, height: size.height)
    }
}

/// Keeps the clock readable where covers lie behind it.
private struct WelcomeShade: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LinearGradient(
            colors: [.black.opacity(colorScheme == .dark ? 0.66 : 0.5), .clear], startPoint: .top, endPoint: .bottom
        )
        .frame(height: 100)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct AllstarrIntroView: View {
    var showsPageDots = true
    let onContinue: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    var body: some View {
        ScrollView {
            VStack(alignment: ThisDevice.isPad ? .center : .leading, spacing: SongbirdSpacing.l) {
                if !ThisDevice.isPad { AllstarrChip().environment(\.secondaryTextOpacity, 0.72) }
                OnboardingHeading(
                    title: "Even better with allstarr",
                    detail:
                        "allstarr adds mixes, more lyrics and karaoke to your server. Songbird finds it by itself."
                )
                OnboardingBox {
                    FeatureRow(
                        symbol: "square.grid.2x2.fill", text: "Mixes made for you",
                        detail: "Made from what you actually play, and most are new every day.")
                    FeatureRow(
                        symbol: "dot.radiowaves.left.and.right", text: "Your services, one library",
                        detail: "Search and play from the streaming services you've connected.")
                    FeatureRow(
                        symbol: "star.fill", text: "Favorites keep a copy",
                        detail: "Your server can save the songs you favorite.")
                    FeatureRow(
                        symbol: "wand.and.stars", text: "Fix it yourself",
                        detail: "Wrong song or wrong lyrics? Just pick the right one.")
                }

                if buttonsFollowContent {
                    bottomControls
                        .padding(.top, SongbirdSpacing.xs)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SongbirdSpacing.xxl)
            .padding(.top, SongbirdSpacing.m)
            .padding(.bottom, SongbirdSpacing.l)
            .onboardingWidth(pad: 460)
        }
        .onboardingCentersOnPad()
        .onboardingFoot(isShown: !buttonsFollowContent) { bottomControls }
        .onboardingPage()
        #if DEBUG
        .debugRouteLoaded("onboarding-allstarr")
        #endif
    }

    private var buttonsFollowContent: Bool {
        OnboardingButtons.followContent(dynamicTypeSize, isPhoneLandscape: isPhoneLandscape)
    }

    private var bottomControls: some View {
        VStack(spacing: 14) {
            if showsPageDots { OnboardingDots(current: 1) }
            Button(action: onContinue) {
                Text("Continue")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.onboarding)
            Text("Songbird also works with Jellyfin and Subsonic servers.")
                .font(.footnote)
                .foregroundStyle(.onboardingSoft)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One thing Songbird does, and in a second line more about it.
private struct FeatureRow: View {
    let symbol: String
    let text: LocalizedStringKey
    var detail: LocalizedStringKey?
    /// Grows with the text, up to where the words still have most of the row.
    @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = 26

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .frame(width: min(symbolWidth, 52))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(text)
                    .font(.body.weight(detail == nil ? .medium : .semibold))
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.onboardingSoft)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, OnboardingPane.margin)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }
}

#Preview("Welcome") {
    NavigationStack { WelcomeView {} }
        .background { OnboardingBackdrop() }
}

#Preview("Welcome · Landscape", traits: .fixedLayout(width: 844, height: 390)) {
    NavigationStack { WelcomeView {} }
        .background { OnboardingBackdrop() }
        .environment(\.verticalSizeClass, .compact)
}

#Preview("Welcome · Accessibility") {
    NavigationStack { WelcomeView {} }
        .background { OnboardingBackdrop() }
        .dynamicTypeSize(.accessibility5)
}

#Preview("Allstarr") {
    NavigationStack { AllstarrIntroView {} }
        .background { OnboardingBackdrop() }
}

#Preview("Allstarr · Accessibility") {
    NavigationStack { AllstarrIntroView {} }
        .background { OnboardingBackdrop() }
        .dynamicTypeSize(.accessibility5)
}
