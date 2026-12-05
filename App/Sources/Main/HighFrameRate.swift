import QuartzCore
import SwiftUI

/// Asks a ProMotion display for 120 Hz while any view holds it. Left to choose, iOS ran the lyrics'
/// `TimelineView(.animation)` at 60 Hz on an iPhone 17 Pro (about 60 surface swaps a second).
@MainActor
final class HighFrameRate {
    static let shared = HighFrameRate()
    private var link: CADisplayLink?
    private var holders = 0

    func begin() {
        holders += 1
        guard link == nil else { return }
        let link = CADisplayLink(target: HighFrameRateTarget.shared, selector: #selector(HighFrameRateTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func end() {
        holders = max(0, holders - 1)
        guard holders == 0 else { return }
        link?.invalidate()
        link = nil
    }
}

@MainActor
private final class HighFrameRateTarget: NSObject {
    static let shared = HighFrameRateTarget()
    // The link only states the frame rate; each frame's drawing happens in the views that animate.
    @objc func tick(_ link: CADisplayLink) {}
}

private struct HighFrameRateModifier: ViewModifier {
    let isActive: Bool
    @State private var holds = false

    func body(content: Content) -> some View {
        content
            .onAppear { hold(isActive) }
            .onChange(of: isActive) { _, active in hold(active) }
            .onDisappear { hold(false) }
    }

    private func hold(_ active: Bool) {
        guard active != holds else { return }
        holds = active
        if active { HighFrameRate.shared.begin() } else { HighFrameRate.shared.end() }
    }
}

extension View {
    /// Keeps the display at 120 Hz while `isActive`.
    func highFrameRate(isActive: Bool) -> some View {
        modifier(HighFrameRateModifier(isActive: isActive))
    }
}
