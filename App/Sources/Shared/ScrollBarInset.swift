import SwiftUI

extension View {
    /// Starts the scroll bar under the top bar's buttons on a page whose cover runs up behind them. Otherwise its
    /// first stretch lies beside the buttons, and a finger that reaches for it presses one of them.
    func scrollBarBelowTopBar(_ topInset: CGFloat) -> some View {
        contentMargins(.top, topInset, for: .scrollIndicators)
    }
}
