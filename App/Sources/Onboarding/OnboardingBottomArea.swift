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
    func onboardingWidth() -> some View {
        modifier(OnboardingWidth())
    }
}

private struct OnboardingWidth: ViewModifier {
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: isPhoneLandscape ? 700 : 520)
            .frame(maxWidth: .infinity)
    }
}
