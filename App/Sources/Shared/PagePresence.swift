import DesignSystem
import SwiftUI
import UIKit

/// Whether a page is in the window right now, asked of the view it is drawn in.
///
/// `onAppear` and `onDisappear` tell of a change, and a window that opens with its sidebar can hand a tab's first page
/// around before it stays: a page that waited for them could be on screen without knowing it.
@MainActor
final class PagePresence {
    fileprivate weak var view: UIView?
    /// Where the page lies, once that is known since it came on screen. A tab left while the sidebar moved still holds
    /// the room it had then.
    var freshPlace: PagePlace?
    /// Stays true for a moment after the page has left the window. As the sidebar opens or closes, the system takes the
    /// page out and puts it back at once; taken for a page that is new on screen, it jumped to its new place.
    private(set) var isOnScreen = false

    fileprivate func windowChanged(_ changed: @escaping (Bool) -> Void) {
        if view?.window != nil {
            guard !isOnScreen else { return }
            isOnScreen = true
            changed(true)
        } else {
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard isOnScreen, view?.window == nil else { return }
                isOnScreen = false
                changed(false)
            }
        }
    }
}

/// The empty view behind a page that `PagePresence` asks. It also tells the window's `PageRoom` whether the sidebar is
/// out, which the system says to what is in the tabs alone, and says as the sidebar starts to come or go. A page under
/// the sidebar has no other way to know: its own room stays the same.
struct PagePresenceProbe: View {
    let presence: PagePresence
    /// Called when the page comes into the window, and when it leaves it.
    let changed: (Bool) -> Void
    @Environment(PageRoom.self) private var room: PageRoom?
    @Environment(\.tabBarPlacement) private var tabBarPlacement
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PresenceView(presence: presence) { isOnScreen in
            // The first page there is says how the window opened. Later ones have nothing new, and can be a moment late.
            if isOnScreen, let room, room.sidebar == .unknown { room.note(sidebarIsOut: tabBarPlacement == .sidebar) }
            changed(isOnScreen)
        }
        .onChange(of: tabBarPlacement) {
            guard presence.isOnScreen, let room else { return }
            withAnimation(reduceMotion || !room.isSettled ? nil : SongbirdMotion.sidebar) {
                room.note(sidebarIsOut: tabBarPlacement == .sidebar)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct PresenceView: UIViewRepresentable {
    let presence: PagePresence
    let changed: (Bool) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {
        view.moved = { [presence, changed] in presence.windowChanged(changed) }
        presence.view = view
    }

    final class Probe: UIView {
        var moved: () -> Void = {}

        override func didMoveToWindow() {
            super.didMoveToWindow()
            moved()
        }
    }
}

/// Finds how wide the sidebar it stands in is: what holds it there and is narrower than the window.
struct SidebarSpanProbe: UIViewRepresentable {
    let found: (CGFloat) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.found = found
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.found = found }

    final class Probe: UIView {
        var found: (CGFloat) -> Void = { _ in }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            measure()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            measure()
        }

        /// Once everything around it has its size too.
        private func measure() {
            Task { [weak self] in
                guard let self, let window else { return }
                var holder: UIView = self
                while let parent = holder.superview, parent.bounds.width < window.bounds.width - 1 { holder = parent }
                found(holder.bounds.width)
            }
        }
    }
}
