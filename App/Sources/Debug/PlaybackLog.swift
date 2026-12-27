#if DEBUG
import Foundation
import Observation
import OSLog
import PlaybackEngine
import Player
import UIKit

// What playback did, kept for when a song didn't play and nobody was watching. Test phones run Debug builds, so
// this is on for them and absent from a release build. One file, `playback.log`, in the Diagnostics folder
// (pulled the same way as the stall log, see `StallRecorder`), one line an event, tab-separated (time, event):
// - `state …`: the player's song, status, error, connection wait and notice, each time one of them changes;
// - `page …`: how long an album's songs took and what became of the wait;
// - `<category> …`: the app's own stream, engine, network, audio-session and playback-reporting messages, copied
//   from the system log every few seconds and when the app leaves the screen. The system log keeps them only
//   minutes on a busy phone and isn't read off it over Wi-Fi; this file is.
@MainActor
final class PlaybackLog {
    static let shared = PlaybackLog()

    private nonisolated static let categories: Set<String> = [
        "stream", "engine", "network", "audio-session", "playback-reporting", "launch", "search", "autoplay", "artwork",
        "page", "cast",
    ]
    private var player: PlayerController?
    private var lastState = ""
    private var copiedThrough = Date.now
    private var isCopying = false
    private var copyTask: Task<Void, Never>?

    func start(player: PlayerController) {
        guard self.player == nil else { return }
        self.player = player
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
        PlaybackLogFile.append([(.now, "launch \(version)"), (.now, Self.describeHeat())])
        watch()
        // A hot phone draws fewer frames than it's asked for, which the stall log can't tell from slow code.
        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { _ in
            PlaybackLogFile.append([(.now, Self.describeHeat())])
        }
        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { _ in
            PlaybackLogFile.append([(.now, Self.describeHeat())])
        }
        copyTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                self?.copySystemLog()
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.copySystemLog() }
        }
    }

    /// Writes the player's state, then watches it again: Observation reports one change at a time.
    private func watch() {
        guard let player else { return }
        let state = withObservationTracking {
            Self.describe(player)
        } onChange: {
            Task { @MainActor [weak self] in self?.watch() }
        }
        guard state != lastState else { return }
        lastState = state
        PlaybackLogFile.append([(.now, "state " + state)])
        // iOS puts the app to sleep soon after a pause in the background, before the next copy, and why the music
        // stopped was lost with it.
        if player.status != .playing {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.copySystemLog()
            }
        }
    }

    private nonisolated static func describeHeat() -> String {
        let state =
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: "nominal"
            case .fair: "fair"
            case .serious: "serious"
            case .critical: "critical"
            @unknown default: "unknown"
            }
        return "device thermal=\(state) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)"
    }

    private static func describe(_ player: PlayerController) -> String {
        var parts: [String] = []
        if let track = player.currentTrack {
            parts.append("song=\(track.id) \"\(track.title)\"")
        } else {
            parts.append("song=none")
        }
        parts.append("status=\(status(player.status))")
        if player.isWaitingForConnection {
            parts.append(player.isWaitingForServer ? "waiting-for-server" : "waiting-for-connection")
            if let detail = player.serverWaitDetail { parts.append("server=\"\(detail)\"") }
        }
        if let error = player.lastError { parts.append("error=\"\(error)\"") }
        if let notice = player.playbackNotice { parts.append("notice=\(notice.kind)") }
        if let device = player.remoteDeviceName { parts.append("on=\"\(device)\"") }
        return parts.joined(separator: " ")
    }

    private static func status(_ status: PlaybackStatus) -> String {
        switch status {
        case .idle: "idle"
        case .loading: "loading"
        case .playing: "playing"
        case .paused: "paused"
        case .buffering: "buffering"
        case .failed(let message): "failed \"\(message)\""
        }
    }

    /// Copies the app's own messages logged since the last copy. Reading the log store takes a moment, so it runs
    /// off the main thread, one copy at a time.
    private func copySystemLog() {
        guard !isCopying else { return }
        isCopying = true
        let since = copiedThrough
        Task.detached(priority: .utility) { [weak self] in
            let (lines, newest) = Self.messages(since: since)
            if !lines.isEmpty { PlaybackLogFile.append(lines) }
            await MainActor.run {
                if let newest { self?.copiedThrough = newest }
                self?.isCopying = false
            }
        }
    }

    private nonisolated static func messages(since: Date) -> ([(Date, String)], Date?) {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
            let entries = try? store.getEntries(
                at: store.position(date: since),
                matching: NSPredicate(format: "subsystem == %@", "me.joshpatra.songbird")
            )
        else { return ([], nil) }
        var lines: [(Date, String)] = []
        var newest: Date?
        for case let entry as OSLogEntryLog in entries where entry.date > since {
            newest = max(newest ?? entry.date, entry.date)
            guard categories.contains(entry.category) else { continue }
            lines.append((entry.date, "\(entry.category) \(entry.composedMessage)"))
        }
        return (lines, newest)
    }
}

/// The playback log on disk. Over its limit the older half goes, as with the stall log.
enum PlaybackLogFile {
    private static let queue = DispatchQueue(label: "me.joshpatra.songbird.playback-log", qos: .utility)
    private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let limit = 2_000_000

    static var url: URL { DiagnosticsFolder.url.appendingPathComponent("playback.log") }

    static func append(_ lines: [(Date, String)]) {
        let text = lines.map { "\($0.0.formatted(style))\t\($0.1.replacingOccurrences(of: "\n", with: " "))\n" }
            .joined()
        queue.async {
            try? FileManager.default.createDirectory(at: DiagnosticsFolder.url, withIntermediateDirectories: true)
            guard let data = text.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                let size = (try? handle.seekToEnd()) ?? 0
                try? handle.write(contentsOf: data)
                if size > UInt64(limit), let all = try? Data(contentsOf: url) {
                    let kept = all.suffix(limit / 2)
                    let start = kept.firstIndex(of: 0x0A).map { kept.index(after: $0) } ?? kept.startIndex
                    try? Data(kept[start...]).write(to: url, options: .atomic)
                }
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
#endif
