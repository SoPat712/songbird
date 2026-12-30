import SwiftUI

extension View {
    /// Alerts and sheets of a tile or a row, made with the first one that is shown and kept from then on.
    ///
    /// Set on the row itself, each of them is worked out again with every change around the row, down to a window that
    /// another one comes in front of, and a page of covers has a hundred and more of them for one that is ever seen.
    ///
    /// - Parameters:
    ///   - isShown: Whether one of them is to be on screen.
    ///   - presentations: What to hang them on, and the alerts and sheets on it.
    func rarely<Presentations: View>(
        _ isShown: Bool, @ViewBuilder present presentations: @escaping (Color) -> Presentations
    ) -> some View {
        modifier(RarePresentations(isShown: isShown, presentations: presentations))
    }
}

private struct RarePresentations<Presentations: View>: ViewModifier {
    let isShown: Bool
    let presentations: (Color) -> Presentations
    /// One that is on its way out still needs what it hangs on.
    @State private var wasShown = false

    func body(content: Content) -> some View {
        content
            .background {
                if isShown || wasShown { presentations(Color.clear) }
            }
            .onChange(of: isShown) { if isShown { wasShown = true } }
    }
}
