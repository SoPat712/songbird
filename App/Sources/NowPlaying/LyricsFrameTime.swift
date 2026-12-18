import Foundation
import LyricsKit
import PlaybackEngine

/// The host time a lyrics frame is drawn for. SwiftUI builds a frame about one refresh before the screen
/// shows it and the compositor adds another, so sampling the clock at the current time drew every frame
/// for a moment already past by the time it appeared.
@MainActor
enum LyricsFrameTime {
    /// Two ProMotion refreshes; one refresh on a 60 Hz screen.
    static let displayLatency: TimeInterval = 1.0 / 60

    /// Host-clock seconds for the frame being built now.
    static var hostTime: TimeInterval {
        #if DEBUG
        // A frame recorder stepping through a fixture's song holds the clock still between frames.
        if let stepped = DebugFrameRecorder.steppedHostTime { return stepped }
        #endif
        return PlaybackTimingAnchor.currentHostTime + displayLatency + tuning
    }

    #if DEBUG
    /// The UserDefaults key for the test-build timing offset, in milliseconds.
    static let tuningKey = "debug.lyricsTimingOffset"
    /// A test-build offset in seconds, set in Settings › Playback; positive shows lyrics earlier.
    static var tuning: TimeInterval = UserDefaults.standard.double(forKey: tuningKey) / 1000
    #else
    static let tuning: TimeInterval = 0
    #endif
}

/// The word sweep's feather width and small timing-smoothing window.
@MainActor
enum LyricsSweepTuning {
    #if DEBUG
    /// The UserDefaults key for the test-build feather width, relative to the font size.
    static let edgeKey = "debug.lyricsSourceSweepEdge"
    /// Set in Settings › Playback in test builds.
    static var edge = UserDefaults.standard.object(forKey: edgeKey) as? Double ?? LyricsStyle.softSweepEdge
    static let smoothingKey = "debug.lyricsWordSmoothingMilliseconds"
    static var smoothing: TimeInterval =
        (UserDefaults.standard.object(forKey: smoothingKey) as? Double)
        .map { $0 / 1000 } ?? LyricsStyle.softSweepSmoothing
    #else
    static let edge = LyricsStyle.softSweepEdge
    static let smoothing = LyricsStyle.softSweepSmoothing
    #endif
}
