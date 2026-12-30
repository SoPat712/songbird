import DesignSystem
import SwiftUI

extension View {
    /// Buttons at the foot of a phone's page, under the thumb. What scrolls under them fades into the page's colors.
    func onboardingFoot(isShown: Bool, @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(OnboardingFoot(isShown: isShown, foot: content))
    }

    /// Keeps the setup's fields and buttons at a comfortable width in the middle of an iPad or a phone on its side.
    /// `pad` is the width on an iPad.
    func onboardingWidth(pad: CGFloat = 420) -> some View {
        modifier(OnboardingWidth(padWidth: pad))
    }

    /// Stands a short page in the middle of an iPad instead of at its top. A phone's page starts at the top.
    @ViewBuilder
    func onboardingCentersOnPad() -> some View {
        if ThisDevice.isPad {
            defaultScrollAnchor(.center, for: .alignment)
        } else {
            self
        }
    }
}

/// Where the setup's buttons go: at the bottom of a phone, under the thumb, and right after the page's words
/// where that is far from them (an iPad) or takes the room they need.
@MainActor
enum OnboardingButtons {
    static func followContent(_ dynamicTypeSize: DynamicTypeSize, isPhoneLandscape: Bool) -> Bool {
        dynamicTypeSize.isAccessibilitySize || isPhoneLandscape || ThisDevice.isPad
    }
}

private struct OnboardingFoot<Foot: View>: ViewModifier {
    let isShown: Bool
    @ViewBuilder let foot: () -> Foot
    @State private var isOverWords = false

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if isShown {
                    foot()
                        .environment(\.isOverOnboardingWords, isOverWords)
                        .padding(.horizontal, SongbirdSpacing.xxl)
                        .padding(.top, SongbirdSpacing.m)
                        .padding(.bottom, SongbirdSpacing.s)
                        .onboardingWidth()
                }
            }
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentSize.height - ($0.contentOffset.y + $0.containerSize.height - $0.contentInsets.bottom) > 2
            } action: { _, isOver in
                isOverWords = isOver
            }
    }
}

extension EnvironmentValues {
    /// More of the page's words are under the buttons at its foot: larger text or a small phone.
    @Entry var isOverOnboardingWords = false
}

private struct OnboardingWidth: ViewModifier {
    let padWidth: CGFloat
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            // The margins on both sides are inside it. The largest text needs all the room there is.
            .frame(maxWidth: ThisDevice.isPad && !dynamicTypeSize.isAccessibilitySize ? padWidth + 48 : 520)
            .frame(maxWidth: .infinity)
    }
}
