import SwiftUI

/// `-SongbirdDebugSkip lyrics,background,controls`: leaves those parts out of Now Playing, so device runs can measure
/// what each costs to build. Always false outside debug builds.
enum NowPlayingDebugSkip {
    #if DEBUG
    private static let parts: Set<String> = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-SongbirdDebugSkip"), arguments.indices.contains(index + 1) else {
            return []
        }
        return Set(arguments[index + 1].split(separator: ",").map(String.init))
    }()
    static func skips(_ part: String) -> Bool { parts.contains(part) }
    #else
    static func skips(_ part: String) -> Bool { false }
    #endif
}

extension View {
    /// `transform`, unless a test build leaves `part` out (`-SongbirdDebugSkip`) to measure what it costs.
    @ViewBuilder
    func unlessSkipped<Changed: View>(
        _ part: String, @ViewBuilder transform: (Self) -> Changed
    ) -> some View {
        #if DEBUG
        if NowPlayingDebugSkip.skips(part) { self } else { transform(self) }
        #else
        transform(self)
        #endif
    }
}

/// `-SongbirdDebugBodyCounts`: counts how often chosen views rebuild, printed with each hitch step, so a change that
/// stops needless rebuilds can be checked exactly in the simulator, where CPU pauses make timings unreliable.
enum DebugBodyCount {
    #if DEBUG
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugBodyCounts")
    @MainActor private static var counts: [String: Int] = [:]

    @MainActor static func tick(_ name: String) {
        guard isEnabled else { return }
        counts[name, default: 0] += 1
    }

    /// The counts since the last call, busiest first.
    @MainActor static func drain() -> String {
        defer { counts = [:] }
        return counts.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }
    #else
    @inline(__always) static func tick(_ name: String) {}
    #endif
}

#if DEBUG
import OSLog
import Player
import QuartzCore
import UIKit

/// `-SongbirdDebugLayerDraws`: which of SwiftUI's own drawn layers (`RBLayer`: text, shapes, gradients, shadows and
/// canvases, anything Core Animation can't show by itself) are drawn again, and how long the main thread spent in
/// each, printed with each hitch step. A drawn layer whose content changes is drawn on the main thread, which then
/// waits for the GPU to take it: during Up next presses that wait was 68% of the main thread in a
/// simulator sample, and a call-stack sample can't say which layers they were.
@MainActor
enum DebugLayerDraws {
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugLayerDraws")
    private static var draws: [String: (count: Int, seconds: Double)] = [:]
    private static var isInstalled = false

    static func install() {
        guard isEnabled, !isInstalled, let drawn: AnyClass = NSClassFromString("RBLayer") else { return }
        isInstalled = true
        let selector = #selector(CALayer.display)
        guard let method = class_getInstanceMethod(drawn, selector) else { return }
        typealias Display = @convention(c) (CALayer, Selector) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Display.self)
        let counted: @convention(block) (CALayer) -> Void = { layer in
            let began = CACurrentMediaTime()
            original(layer, selector)
            let took = CACurrentMediaTime() - began
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated {
                let name = describe(layer)
                let before = draws[name] ?? (0, 0)
                draws[name] = (before.count + 1, before.seconds + took)
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(counted))
    }

    /// The layer's size and place on screen, and the nearest views above it that have a name of their own.
    private static func describe(_ layer: CALayer) -> String {
        let frame = layer.convert(layer.bounds, to: nil)
        var owners: [String] = []
        var above: CALayer? = layer
        while let current = above, owners.count < 3 {
            if let view = current.delegate as? UIView {
                var name = String(describing: type(of: view))
                if let cut = name.firstIndex(of: "<") {
                    // A hosting view is named by its whole content type; the first words of it say which one it is.
                    name = String(name[..<cut]) + "<" + name[name.index(after: cut)...].prefix(48)
                }
                if !["_UIGraphicsView", "CGDrawingView", "UIView"].contains(name), owners.last != name {
                    owners.append(name)
                }
            }
            above = current.superlayer
        }
        return
            "\(Int(frame.width))x\(Int(frame.height)) at \(Int(frame.minX)),\(Int(frame.minY)) in \(owners.joined(separator: " < "))"
    }

    /// The draws since the last call, the costliest first.
    static func drain() -> String {
        defer { draws = [:] }
        let total = draws.values.reduce(0) { $0 + $1.seconds }
        let rows = draws.sorted { $0.value.seconds > $1.value.seconds }.prefix(12)
            .map { "\n    \($0.value.count)x \(Int($0.value.seconds * 1000)) ms  \($0.key)" }
        return "\(draws.values.reduce(0) { $0 + $1.count }) draws of \(draws.count) layers, \(Int(total * 1000)) ms"
            + rows.joined()
    }
}

/// Notes the player's status and clock changes for `DebugHitchProbe`, from a view of its own so nothing else redraws.
struct DebugPlayerEvents: View {
    let player: PlayerController

    var body: some View {
        Color.clear
            .onChange(of: player.status) { _, status in DebugHitchProbe.note("status \(status)") }
            .onChange(of: player.lyricsClock.anchor) { _, anchor in
                DebugHitchProbe.note("clock anchor rate \(anchor.rate)")
            }
    }
}

/// `-SongbirdDebugHitches`: logs every frame that arrives late, tagged with the debug tour's current step, to the
/// "hitch" log category, so a simulator or device run says which interaction dropped frames without Instruments.
/// Read it with `log show --predicate 'subsystem == "me.joshpatra.songbird" AND category == "hitch"'`.
@MainActor
final class DebugHitchProbe: NSObject {
    static let shared = DebugHitchProbe()
    static let isRequested = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugHitches")

    private let logger = Logger(subsystem: "me.joshpatra.songbird", category: "hitch")
    /// Each step as a point of interest, so a Time Profiler recording shows which step the work belongs to.
    private let signposter = OSSignposter(subsystem: "me.joshpatra.songbird", category: .pointsOfInterest)
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var step = "launch"
    private var stepStarted: CFTimeInterval = 0
    private var droppedInStep: Double = 0
    private var hitchesInStep = 0
    /// Main-thread work per run loop turn, wake to sleep, including the Core Animation commit: steadier than frame
    /// gaps in the simulator, whose 60 Hz pacing follows the Mac's load.
    private var observers: [CFRunLoopObserver] = []
    private var turnStarted: CFTimeInterval = 0
    private var longestTurn: Double = 0
    private var slowTurns = 0

    static func startIfRequested() {
        guard isRequested, shared.link == nil else { return }
        // Line by line even when stdout is a file (the simulator's --stdout), so lines survive the app being stopped.
        setvbuf(stdout, nil, _IOLBF, 0)
        // A hands-free run on the phone must not be cut short by Auto-Lock.
        UIApplication.shared.isIdleTimerDisabled = true
        let link = CADisplayLink(target: shared, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        shared.link = link
        // First to run after waking and last before sleeping, so the commit observers fall inside the turn.
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, .min) {
            _, _ in
            MainActor.assumeIsolated { shared.turnStarted = CACurrentMediaTime() }
        }
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) {
            _, _ in
            MainActor.assumeIsolated { shared.endTurn() }
        }
        for observer in [wake, sleep].compactMap({ $0 }) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            shared.observers.append(observer)
        }
        shared.stepStarted = CACurrentMediaTime()
        DebugLayerDraws.install()
    }

    /// Closes the current step with its totals and starts counting the next.
    static func mark(_ step: String) {
        StallStacks.step = step
        guard isRequested else { return }
        shared.close()
        shared.signposter.emitEvent("step", "\(step, privacy: .public)")
        shared.step = step
        shared.stepStarted = CACurrentMediaTime()
    }

    /// Something that happened during the current step, with how long after the step began, to line up with hitches.
    static func note(_ event: String) {
        guard isRequested else { return }
        print("EVENT +\(Int((CACurrentMediaTime() - shared.stepStarted) * 1000)) ms \(event) during \(shared.step)")
    }

    private func close() {
        let seconds = CACurrentMediaTime() - stepStarted
        let summary =
            "step \(step): \(hitchesInStep) hitches, \(Int(droppedInStep * 1000)) ms late over \(String(format: "%.1f", seconds)) s"
        logger.log("\(summary, privacy: .public)")
        // Also on stdout, so `devicectl device process launch --console` shows it live from the phone.
        print("HITCH \(summary)")
        if DebugBodyCount.isEnabled { print("BODIES step \(step): \(DebugBodyCount.drain())") }
        if DebugLayerDraws.isEnabled { print("DRAWS step \(step): \(DebugLayerDraws.drain())") }
        print("BUSY step \(step): longest turn \(Int(longestTurn * 1000)) ms, \(slowTurns) turns over 8 ms")
        droppedInStep = 0
        hitchesInStep = 0
        longestTurn = 0
        slowTurns = 0
    }

    private func endTurn() {
        guard turnStarted > 0 else { return }
        let busy = CACurrentMediaTime() - turnStarted
        turnStarted = 0
        longestTurn = max(longestTurn, busy)
        if busy > 0.008 { slowTurns += 1 }
    }

    @objc private func tick(_ link: CADisplayLink) {
        defer { lastTimestamp = link.timestamp }
        guard lastTimestamp > 0 else { return }
        let frame = max(1.0 / 120, link.targetTimestamp - link.timestamp)
        let gap = link.timestamp - lastTimestamp
        // A frame later than one and a half intervals means at least one was skipped.
        guard gap > frame * 1.5 else { return }
        hitchesInStep += 1
        droppedInStep += gap - frame
        logger.log("hitch \(Int(gap * 1000)) ms during \(self.step, privacy: .public)")
        // When the late frame arrived, after the step began, so it lines up with the step's events.
        print("HITCH \(Int(gap * 1000)) ms during \(step) at +\(Int((link.timestamp - stepStarted) * 1000)) ms")
    }
}
#endif
