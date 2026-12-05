/// How often the word sweep advances. The sweep redraws its line's glyphs on the main thread (a dim, a glow and a
/// lit pass per word or letter), and a long word-timed line, or background vocals sweeping at once, cost more than a
/// 120 Hz frame. The main thread then stayed busy until iOS killed the app (2026-11-11). While frames arrive on
/// time the sweep advances every frame; when a fifth of a window's frames run late it advances every second, then
/// every fourth frame, and it steps back after two seconds without a late frame. The lines keep moving every frame.
struct LyricsSweepGovernor {
    static let window = 30
    static let lateFramesToSlow = 6
    static let cleanWindowsToSpeedUp = 8
    static let slowestInterval = 4

    /// The sweep advances on every `interval`th frame.
    private(set) var interval = 1
    private var frame = 0
    private var framesInWindow = 0
    private var lateFramesInWindow = 0
    private var cleanWindows = 0

    mutating func shouldAdvance(frameWasLate: Bool) -> Bool {
        framesInWindow += 1
        if frameWasLate { lateFramesInWindow += 1 }
        if framesInWindow == Self.window {
            if lateFramesInWindow >= Self.lateFramesToSlow {
                interval = min(Self.slowestInterval, interval * 2)
                cleanWindows = 0
            } else if lateFramesInWindow == 0, interval > 1 {
                cleanWindows += 1
                if cleanWindows >= Self.cleanWindowsToSpeedUp {
                    interval /= 2
                    cleanWindows = 0
                }
            } else {
                cleanWindows = 0
            }
            framesInWindow = 0
            lateFramesInWindow = 0
        }
        frame += 1
        return frame % interval == 0
    }
}
