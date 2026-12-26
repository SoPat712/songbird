import DesignSystem
import SwiftUI
import UIKit

struct WelcomeView: View {
    let onContinue: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 40

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                if isPhoneLandscape {
                    PhoneLandscapeHeader {
                        CoverCollage()
                            .clipped()
                            .mask(
                                LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                    } information: {
                        introduction
                    }
                } else {
                    WelcomeLayout(
                        availableHeight: geometry.size.height, tallestCollage: ThisDevice.isPad ? 620 : 360
                    ) {
                        CoverCollage()
                            .mask(
                                LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom)
                            )
                            .accessibilityHidden(true)
                        introduction
                            .onboardingWidth()
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !buttonsFollowContent {
                OnboardingBottomArea {
                    bottomControls
                        .padding(.horizontal, SongbirdSpacing.xxl)
                        .padding(.bottom, SongbirdSpacing.l)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        #if DEBUG
        .debugRouteLoaded("onboarding-welcome")
        #endif
    }

    /// The app's own icon as iOS holds it, so a new icon shows here by itself.
    private static let appIcon: UIImage? = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = primary?["CFBundleIconFiles"] as? [String] ?? []
        return (files + ["AppIcon"]).compactMap { UIImage(named: $0) }
            .max { $0.size.width * $0.scale < $1.size.width * $1.scale }
    }()

    private var introduction: some View {
        // A phone on its side is short: everything down to Get Started has to fit without scrolling.
        let isShort = isPhoneLandscape && !dynamicTypeSize.isAccessibilitySize
        return VStack(spacing: 0) {
            if let icon = Self.appIcon {
                Image(uiImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: isShort ? 48 : 76, height: isShort ? 48 : 76)
                    .clipShape(.rect(cornerRadius: isShort ? 11 : 17, style: .continuous))
                    .accessibilityHidden(true)
            }

            Text("Songbird")
                .font(.system(size: isShort ? titleSize * 0.8 : titleSize, weight: .heavy))
                // On a narrow phone with the largest text the name broke in two.
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.top, isShort ? SongbirdSpacing.s : SongbirdSpacing.l)
            Text("Your music, from your own server, beautifully played.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 6)

            VStack(alignment: .leading, spacing: isShort ? SongbirdSpacing.s : SongbirdSpacing.m) {
                FeatureRow(
                    symbol: "quote.bubble", text: String(localized: "Word-by-word lyrics"))
                FeatureRow(symbol: "server.rack", text: String(localized: "Streams from your own server"))
                FeatureRow(symbol: "arrow.down.circle", text: String(localized: "Downloads for when you're offline"))
            }
            .padding(.top, isShort ? SongbirdSpacing.m : 22)

            if buttonsFollowContent {
                bottomControls
                    .padding(.top, isShort ? SongbirdSpacing.m : SongbirdSpacing.xxl)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, SongbirdSpacing.xxl)
        // Keeps Get Started off the edge of an iPad on its side, where the covers take all the room above.
        .padding(.bottom, ThisDevice.isPad ? SongbirdSpacing.l : 0)
    }

    private var buttonsFollowContent: Bool {
        OnboardingButtons.followContent(dynamicTypeSize, isPhoneLandscape: isPhoneLandscape)
    }

    private var bottomControls: some View {
        VStack(spacing: 18) {
            PageDots(count: 3, current: 0)
            Button(action: onContinue) {
                Text("Get Started")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.songbirdPrimary)
            .padButtonWidth()
        }
    }
}

private struct WelcomeLayout: Layout {
    let availableHeight: CGFloat
    let tallestCollage: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 390
        let content = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(
            width: width,
            height: max(availableHeight, collageHeight(content.height) + content.height + SongbirdSpacing.l))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let contentProposal = ProposedViewSize(width: bounds.width, height: nil)
        let content = subviews[1].sizeThatFits(contentProposal)
        let height = collageHeight(content.height)
        subviews[0].place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: height))
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + height), anchor: .topLeading,
            proposal: contentProposal)
    }

    private func collageHeight(_ contentHeight: CGFloat) -> CGFloat {
        // Spend the available height on artwork only after the copy has its full height.
        min(tallestCollage, max(160, availableHeight - contentHeight - SongbirdSpacing.l))
    }
}

struct AllstarrIntroView: View {
    var showsPageDots = true
    let onContinue: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SongbirdSpacing.m) {
                AllstarrChip()
                Text("Even better with allstarr")
                    .font(.largeTitle.bold())
                Text(
                    "allstarr adds mixes, more lyrics and karaoke to your server. Songbird finds it by itself."
                )
                .foregroundStyle(.secondary)

                Group {
                    if isPhoneLandscape || ThisDevice.isPad {
                        LazyVGrid(
                            columns: [
                                GridItem(
                                    .adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 600 : 280),
                                    spacing: SongbirdSpacing.m)
                            ], spacing: SongbirdSpacing.m
                        ) {
                            introCards
                        }
                    } else {
                        VStack(spacing: SongbirdSpacing.m) { introCards }
                    }
                }
                .padding(.top, SongbirdSpacing.m)

                if buttonsFollowContent {
                    bottomControls
                        .frame(maxWidth: ThisDevice.isPad ? .infinity : nil)
                        .padding(.top, SongbirdSpacing.m)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SongbirdSpacing.xxl)
            .padding(.top, SongbirdSpacing.xl)
            .padding(.bottom, SongbirdSpacing.l)
            .onboardingWidth(pad: 760)
        }
        .onboardingCentersOnPad()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !buttonsFollowContent {
                OnboardingBottomArea {
                    bottomControls
                        .padding(.horizontal, SongbirdSpacing.xxl)
                        .padding(.bottom, SongbirdSpacing.s)
                }
            }
        }
        #if DEBUG
        .debugRouteLoaded("onboarding-allstarr")
        #endif
    }

    private var buttonsFollowContent: Bool {
        OnboardingButtons.followContent(dynamicTypeSize, isPhoneLandscape: isPhoneLandscape)
    }

    private var bottomControls: some View {
        VStack(spacing: SongbirdSpacing.m) {
            if showsPageDots { PageDots(count: 3, current: 1) }
            Button(action: onContinue) {
                Text("Continue")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.songbirdPrimary)
            .padButtonWidth()
            Text("Songbird also works with Jellyfin and Subsonic servers.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var introCards: some View {
        IntroCard(
            symbol: "square.grid.2x2.fill", title: String(localized: "Mixes made for you"),
            detail: String(localized: "Fresh every morning, from what you actually play."))
        IntroCard(
            symbol: "dot.radiowaves.left.and.right", title: String(localized: "Your services, one library"),
            detail: String(localized: "Search and play from the streaming services you've connected."))
        IntroCard(
            symbol: "star.fill", title: String(localized: "Favorites keep a copy"),
            detail: String(localized: "Your server can save the songs you favorite."))
        IntroCard(
            symbol: "wand.and.stars", title: String(localized: "Fix it yourself"),
            detail: String(localized: "Wrong song or wrong lyrics? Pick the right one in two taps."))
    }
}

private struct FeatureRow: View {
    let symbol: String
    let text: String
    /// Grows with the text, up to where the words still have most of the row.
    @ScaledMetric(relativeTo: .body) private var scaledSide: CGFloat = 32
    private var side: CGFloat { min(scaledSide, 56) }

    var body: some View {
        HStack(spacing: SongbirdSpacing.m) {
            Image(systemName: symbol)
                .font(.system(size: side * 0.53, weight: .semibold))
                .foregroundStyle(SongbirdColor.accent)
                .frame(width: side, height: side)
                .background(SongbirdColor.accentTint, in: .rect(cornerRadius: SongbirdRadius.coverRow))
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct IntroCard: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(SongbirdColor.accent)
                .frame(width: 64, height: 64)
                .background(Color(.systemBackground), in: .rect(cornerRadius: SongbirdRadius.control))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(SongbirdSpacing.m)
        // Two side by side in landscape are as tall as the longer one.
        .frame(maxHeight: .infinity)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.card))
        .accessibilityElement(children: .combine)
    }
}

#Preview("Welcome") {
    NavigationStack { WelcomeView {} }
}

#Preview("Welcome · Landscape", traits: .fixedLayout(width: 844, height: 390)) {
    NavigationStack { WelcomeView {} }
        .environment(\.verticalSizeClass, .compact)
}

#Preview("Welcome · Accessibility") {
    NavigationStack { WelcomeView {} }
        .dynamicTypeSize(.accessibility5)
}

#Preview("Allstarr") {
    NavigationStack { AllstarrIntroView {} }
}

#Preview("Allstarr · Accessibility") {
    NavigationStack { AllstarrIntroView {} }
        .dynamicTypeSize(.accessibility5)
}

/// A tilted wall of stand-in covers for the welcome screen.
private struct CoverCollage: View {
    private let colors: [Color] = [
        .orange, .pink, .indigo, .teal, .red, .purple, .cyan, .gray, .mint, .yellow, .blue, .brown,
    ]

    var body: some View {
        GeometryReader { proxy in
            if ThisDevice.isPad {
                padWall(proxy.size)
            } else {
                let side = proxy.size.width / 3.4
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 12), count: 4), spacing: 12) {
                    ForEach(colors.indices, id: \.self) { index in cover(index, side: side) }
                }
                .rotationEffect(.degrees(-8))
                .offset(x: -side * 0.4, y: -side * 0.3)
            }
        }
    }

    /// Covers of an album tile's size, as many as fill the room: a phone's four across an iPad were giant tiles, cut
    /// off after a row and a half.
    private func padWall(_ size: CGSize) -> some View {
        let side: CGFloat = 150
        let step = side + 12
        // Turned, the wall has to reach past every edge, by about a seventh of the edge beside it.
        let columns = Int((size.width + size.height * 0.15) / step) + 2
        let rows = Int((size.height + size.width * 0.15) / step) + 2
        return VStack(spacing: 12) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 12) {
                    // Five on from row to row, so that no color stands next to itself.
                    ForEach(0..<columns, id: \.self) { column in cover(row * 5 + column, side: side) }
                }
            }
        }
        .fixedSize()
        .rotationEffect(.degrees(-8))
        .frame(width: size.width, height: size.height)
    }

    private func cover(_ index: Int, side: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: SongbirdRadius.control)
            .fill(colors[index % colors.count].gradient)
            .frame(width: side, height: side)
    }
}
