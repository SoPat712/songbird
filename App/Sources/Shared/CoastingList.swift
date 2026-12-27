import SwiftUI
import UIKit

/// Stops a list that still coasts from a swipe. Taken to a letter, it would coast on from there, or not go there at all,
/// and SwiftUI has no way to end the momentum: its scroll view has.
@MainActor
final class CoastingList {
    fileprivate(set) weak var scrollView: UIScrollView?

    /// True when it was coasting.
    @discardableResult
    func stop() -> Bool {
        guard let scrollView, scrollView.isDecelerating else { return false }
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        return true
    }
}

extension View {
    /// On something that always stands in the list, such as its page's title.
    func standsIn(_ list: CoastingList) -> some View {
        background { ScrollViewFinder(list: list) }
    }
}

private struct ScrollViewFinder: UIViewRepresentable {
    let list: CoastingList

    func makeUIView(context: Context) -> FinderView { FinderView(list: list) }

    func updateUIView(_ view: FinderView, context: Context) {}

    final class FinderView: UIView {
        private let list: CoastingList

        init(list: CoastingList) {
            self.list = list
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var view = superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            list.scrollView = view as? UIScrollView
        }
    }
}
