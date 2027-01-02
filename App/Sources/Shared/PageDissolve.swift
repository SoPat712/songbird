import SwiftUI
import UIKit

extension Transaction {
    /// The page is making room for the sidebar, or taking that room back (`measuresWidePage`).
    @Entry var movesSidebar = false
}

extension View {
    /// For a page that is laid out differently once the sidebar leaves it less room. Its parts don't glide from one
    /// layout to the other: headers and tiles flew across each other, and every step laid the page out again. The page
    /// takes its new layout at once, and a picture of the old one fades away over it.
    ///
    /// - Parameter layout: What tells the page's layouts apart.
    func dissolves<Layout: Equatable>(between layout: Layout) -> some View {
        modifier(PageDissolving(layout: layout))
    }
}

private struct PageDissolving<Layout: Equatable>: ViewModifier {
    let layout: Layout

    func body(content: Content) -> some View {
        content
            .transaction(value: layout) { if $0.movesSidebar { $0.animation = nil } }
            .background { OldLayoutPicture(layout: layout).accessibilityHidden(true) }
    }
}

private struct OldLayoutPicture<Layout: Equatable>: UIViewRepresentable {
    let layout: Layout

    func makeCoordinator() -> Coordinator { Coordinator(layout: layout) }

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ view: UIView, context: Context) {
        let old = context.coordinator.layout
        context.coordinator.layout = layout
        if old != layout, context.transaction.movesSidebar { context.coordinator.fade(over: view) }
    }

    @MainActor
    final class Coordinator {
        var layout: Layout
        private weak var picture: UIView?

        init(layout: Layout) { self.layout = layout }

        /// The new layout is only being made, so what is on screen is still the old one.
        func fade(over view: UIView) {
            guard let page = view.owningController?.viewIfLoaded, page.window != nil,
                let new = page.snapshotView(afterScreenUpdates: false)
            else { return }
            // Where the page changes back before the last picture has gone, the new one shows that too.
            picture?.removeFromSuperview()
            picture = new
            new.isUserInteractionEnabled = false
            UIView.performWithoutAnimation {
                new.frame = page.bounds
                page.addSubview(new)
            }
            UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseOut) {
                new.alpha = 0
            } completion: { _ in
                new.removeFromSuperview()
            }
        }
    }
}

extension UIView {
    fileprivate var owningController: UIViewController? {
        sequence(first: self as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
    }
}
