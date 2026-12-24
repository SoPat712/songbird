#if DEBUG
import PlaybackEngine
import Player
import UIKit

/// `-SongbirdDebugRecordFrames <per second>`: saves the upper part of the screen as JPEGs named by the song's position
/// in milliseconds (Caches/DebugFrames), so two builds can be compared at the same moments of a song whatever the
/// simulator's pace. The simulator's own recorder stalls whenever the CPU guard pauses it, and a recorder that is
/// killed can leave it busy until the simulator restarts.
///
/// With `-SongbirdDebugFramesByTime` the frames are named by milliseconds since recording began instead, for
/// following one moment across a song change (positions start again at zero with each song).
///
/// `-SongbirdDebugFramesWhole` saves the whole screen, for following the controls under the lyrics.
///
/// With `-SongbirdDebugFrameStep <ms>` on a playing fixture (`-SongbirdDebugFixturePlays`), the lyrics' clock stands
/// still and moves on by that much after each saved frame, so every moment of the song is caught however slowly the
/// simulator runs. The sweep, the lit words and which line is current follow the clock exactly; line changes and
/// other springs run in real time and so look quick beside it.
@MainActor
final class DebugFrameRecorder: NSObject {
    /// The host time the lyrics draw for while stepping; nil when they follow the real clock.
    private(set) static var steppedHostTime: TimeInterval?

    private static var shared: DebugFrameRecorder?
    private static let writes = DispatchQueue(label: "me.joshpatra.songbird.debug-frames")

    private let player: PlayerController?
    private let fixturePosition: TimeInterval
    private let step: TimeInterval?
    private let folder: URL
    private var link: CADisplayLink?
    private var lastPosition = -1
    private let byTime = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugFramesByTime")
    /// The lyrics sit in the upper part; the control panel below them is seldom needed.
    private let share = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugFramesWhole") ? 1 : 0.64
    private let began = ProcessInfo.processInfo.systemUptime
    private var phase = 0

    /// - Parameter fixturePosition: Where a fixture's song starts, for naming its frames.
    static func startIfRequested(player: PlayerController? = nil, fixturePosition: TimeInterval = 0) {
        let arguments = ProcessInfo.processInfo.arguments
        func value(_ name: String) -> Double? {
            guard let flag = arguments.firstIndex(of: name), arguments.indices.contains(flag + 1) else { return nil }
            return Double(arguments[flag + 1])
        }
        guard shared == nil, let rate = value("-SongbirdDebugRecordFrames"), rate > 0,
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return }
        let step =
            player == nil && LyricsDebug.fixturePlays
            ? value("-SongbirdDebugFrameStep").flatMap { $0 > 0 ? $0 / 1_000 : nil } : nil
        let folder = caches.appending(path: "DebugFrames")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recorder = DebugFrameRecorder(player: player, fixturePosition: fixturePosition, step: step, folder: folder)
        if step != nil { steppedHostTime = LyricsDebug.fixtureStart }
        let link = CADisplayLink(target: recorder, selector: #selector(tick))
        let pace = Float(step == nil ? rate : 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: pace, maximum: pace, preferred: pace)
        link.add(to: .main, forMode: .common)
        recorder.link = link
        shared = recorder
    }

    private init(player: PlayerController?, fixturePosition: TimeInterval, step: TimeInterval?, folder: URL) {
        self.player = player
        self.fixturePosition = fixturePosition
        self.step = step
        self.folder = folder
    }

    @objc private func tick() {
        if let step, let hostTime = Self.steppedHostTime {
            // Three refreshes for the lyrics to draw the moment and the screen to show it, then save it and move on.
            phase += 1
            guard phase == 4 else { return }
            phase = 0
            save(position: fixturePosition + hostTime - LyricsDebug.fixtureStart, afterScreenUpdates: true)
            Self.steppedHostTime = hostTime + step
        } else if byTime {
            save(position: ProcessInfo.processInfo.systemUptime - began, afterScreenUpdates: false)
        } else if let player, player.isPlaying {
            // The lyrics draw from this same clock, so a frame's name is the moment its sweep shows.
            save(
                position: player.lyricsClock.position(at: PlaybackTimingAnchor.currentHostTime),
                afterScreenUpdates: false)
        }
    }

    private func save(position seconds: TimeInterval, afterScreenUpdates: Bool) {
        guard
            let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow)
        else { return }
        let position = Int((seconds * 1_000).rounded())
        guard position != lastPosition else { return }
        lastPosition = position
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let size = CGSize(width: window.bounds.width, height: (window.bounds.height * share).rounded())
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterScreenUpdates)
        }
        let url = folder.appending(path: String(format: "%07d.jpg", position))
        Self.writes.async { try? image.jpegData(compressionQuality: 0.85)?.write(to: url) }
    }
}
#endif
