import DesignSystem
import SwiftUI

struct OnboardingBottomArea<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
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
