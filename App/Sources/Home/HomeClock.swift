import SwiftUI

/// The time "3m ago" counts from. Only the texts that say so follow it: with the page itself in a `TimelineView`, every
/// section of Home was built again each minute, and the app stood still for a tenth of a second.
@MainActor
@Observable
final class HomeClock {
    private(set) var now: Date
    /// Changes at midnight only, for what counts in days or months.
    private(set) var day: Date

    init(_ now: Date = .now) {
        self.now = now
        day = Calendar.current.startOfDay(for: now)
    }

    fileprivate func advance() {
        now = .now
        let today = Calendar.current.startOfDay(for: now)
        if day != today { day = today }
    }
}

extension View {
    /// Moves the clock on once a minute while the view is on screen.
    func keepsTime(_ clock: HomeClock) -> some View {
        background { HomeClockHand(clock: clock) }
    }
}

private struct HomeClockHand: View {
    let clock: HomeClock

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Color.clear.onChange(of: context.date, initial: true) { clock.advance() }
        }
        .accessibilityHidden(true)
    }
}
