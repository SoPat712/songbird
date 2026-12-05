import Foundation

/// When a page reloads by itself: when it comes back on screen or the app comes back to the front, once what it
/// shows is older than a minute. Nothing is asked while a page just stays on screen.
enum QuietRefreshRule {
    /// What a page shows counts as current for this long after it loaded.
    static let freshFor: Duration = .seconds(60)

    static func isDue(loadedAt: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Bool {
        loadedAt.duration(to: now) >= freshFor
    }

    /// The most rows a long list may hold and still reload by itself: its reload asks for as many rows as it has
    /// loaded, a request for every hundred or two. Past this it waits for a pull.
    static let longestListReloaded = 600
}
