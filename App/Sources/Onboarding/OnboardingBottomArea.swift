import DesignSystem
import SwiftUI

extension View {
    /// Buttons at the foot of a phone's page, under the thumb. What scrolls under them fades into the page's colors.
    func onboardingFoot(isShown: Bool, @ViewBuilder content: @escaping () -> some View) -> some View {
        scrollEdgeEffectStyle(.soft, for: .bottom)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if isShown {
                    content()
                        .padding(.horizontal, SongbirdSpacing.xxl)
                        .padding(.top, SongbirdSpacing.m)
                        .padding(.bottom, SongbirdSpacing.s)
                        .onboardingWidth()
                }
            }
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
