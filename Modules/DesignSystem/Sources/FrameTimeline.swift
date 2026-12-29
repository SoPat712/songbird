import Observation
import QuartzCore
import SwiftUI

/// A per-frame timeline at the display's full rate, for small drawings that change every frame. SwiftUI's
/// `TimelineView(.animation)` ran at 60 Hz on an iPhone 17 Pro even with `CADisableMinimumFrameDurationOnPhone`; one
/// shared display link held at 120 Hz drives every running `FrameTimeline` instead, and stops when none runs.
public struct FrameTimeline<Content: View>: View {
    private let paused: Bool
    private let content: (Date) -> Content

    public init(paused: Bool = false, @ViewBuilder content: @escaping (Date) -> Content) {
        self.paused = paused
        self.content = content
    }

    public var body: some View {
        FrameTimelineBody(paused: paused, content: content)
    }
}

private struct FrameTimelineBody<Content: View>: View {
    let paused: Bool
    let content: (Date) -> Content
    @State private var holds = false
    @State private var pausedDate = Date()

    var body: some View {
        let date: Date = {
            // Only a running timeline reads the frame, so only it redraws each display frame.
            guard !paused else { return pausedDate }
            return DisplayFrames.shared.date
        }()
        content(date)
            .onAppear { hold(!paused) }
            .onChange(of: paused) { _, paused in
                if paused { pausedDate = DisplayFrames.shared.date }
                hold(!paused)
            }
            .onDisappear { hold(false) }
    }

    private func hold(_ running: Bool) {
        guard running != holds else { return }
        holds = running
        if running { DisplayFrames.shared.retain() } else { DisplayFrames.shared.release() }
    }
}

/// The shared display link behind `FrameTimeline`.
@MainActor
@Observable
final class DisplayFrames {
    static let shared = DisplayFrames()
    // A redraw caused by animated content must not manufacture another frame. In particular, loading dots
    // update observable spring state from onChange(date): Date() in body made that update trigger itself.
    private(set) var date = Date()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored fileprivate private(set) var users = 0

    func retain() {
        users += 1
        guard link == nil else { return }
        // The Mac only compiles this module for its unit tests: nothing is drawn there, and a display link is
        // made from a screen or a view on macOS, never by itself.
        #if canImport(UIKit)
        let link = CADisplayLink(target: DisplayFramesTarget.shared, selector: #selector(DisplayFramesTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        #endif
    }

    func release() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        link?.invalidate()
        link = nil
    }

    fileprivate func advance() { date = Date() }
}

#if DEBUG
/// How many `FrameTimeline`s run at this moment, for the debug power log. One that nobody can see costs as much as one
/// on the screen: each of them has its page looked through again for every frame.
@MainActor
public enum RunningFrameTimelines {
    public static var count: Int { DisplayFrames.shared.users }
}
#endif

@MainActor
private final class DisplayFramesTarget: NSObject {
    static let shared = DisplayFramesTarget()

    @objc func tick(_ link: CADisplayLink) { DisplayFrames.shared.advance() }
}
