import SwiftUI

/// Reloads a page quietly and in place when it is shown again (another tab, back from a pushed page) or the app
/// comes back to the front, once what it holds is older than a minute (`QuietRefreshRule`). The page's first load
/// stays its own.
private struct QuietRefresh: ViewModifier {
    let isEnabled: Bool
    let action: @MainActor () async -> Void
    /// When the page was first shown, or last reloaded from here.
    @State private var loadedAt: ContinuousClock.Instant?
    @State private var isShown = false
    @State private var isReloading = false
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear {
                isShown = true
                // Tabs are made before they are first shown; the minute counts from the first showing.
                if loadedAt == nil { loadedAt = .now } else { reloadIfDue() }
            }
            .onDisappear { isShown = false }
            .onChange(of: scenePhase) {
                if scenePhase == .active, isShown { reloadIfDue() }
            }
    }

    private func reloadIfDue() {
        guard isEnabled, !isReloading, let loadedAt, QuietRefreshRule.isDue(loadedAt: loadedAt, now: .now) else {
            return
        }
        isReloading = true
        Task {
            await action()
            self.loadedAt = .now
            isReloading = false
        }
    }
}

extension View {
    /// Pull to refresh, and the same reload by itself when the page is shown again with what it holds older than a
    /// minute. `automatically` is false where a reload nobody asked for would cost too much, such as a list
    /// scrolled thousands of rows deep.
    func refreshesItself(automatically: Bool = true, _ action: @escaping @MainActor () async -> Void) -> some View {
        modifier(QuietRefresh(isEnabled: automatically, action: action)).refreshable { await action() }
    }

    /// The reload by itself alone, for a page that has no pull to refresh.
    func reloadsWhenShownAgain(_ action: @escaping @MainActor () async -> Void) -> some View {
        modifier(QuietRefresh(isEnabled: true, action: action))
    }
}
