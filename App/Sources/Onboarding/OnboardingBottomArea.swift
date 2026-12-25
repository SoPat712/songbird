import DesignSystem
import SwiftUI

struct OnboardingBottomArea<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .onboardingWidth()
            .padding(.top, SongbirdSpacing.m)
            .background(.background)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(.background)
                    .frame(height: 20)
                    .mask {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    }
                    .offset(y: -20)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

extension View {
    /// Keeps onboarding's fields and buttons at a comfortable width in the middle of an iPad or a phone on its side.
    /// `pad` is the width on an iPad, for a page with room for two columns there.
    func onboardingWidth(pad: CGFloat = 520) -> some View {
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

/// Where onboarding's buttons go: at the bottom of a phone, under the thumb, and right after the page's words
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

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: isPhoneLandscape ? 700 : ThisDevice.isPad ? padWidth : 520)
            .frame(maxWidth: .infinity)
    }
}
