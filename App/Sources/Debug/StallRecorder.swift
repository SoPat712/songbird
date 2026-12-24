#if DEBUG
import DesignSystem
import Foundation
import MetricKit
import os
import OSLog
import Player
import QuartzCore
import SwiftUI
import UIKit

// Stutter, written down while the app is used. Test phones run Debug builds, so this is on for them
// and absent from a release build.
//
// Two records, both under Application Support/Songbird/Diagnostics:
// - `stalls.log`: every turn of the main thread longer than 50 ms while the app is in front, with the screen and
//   the last thing that happened. A stalled main thread is what a dropped-frame stutter usually is; a hitch made
//   in the render server alone is not seen here.
// - `metrics-*.json` and `diagnostics-*.json`: what iOS itself reports through MetricKit, about once a day: the
//   hitch time ratio of the app's animations and scrolling, and a call stack for every hang.
// - `stall-stacks.log`, when asked for: what the main thread was doing during each stall (`StallStacks`).
// Read them in Settings › Test tuning, or pull them from the phone:
//   xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
//     --domain-identifier me.joshpatra.songbird --source "Library/Application Support/Songbird/Diagnostics" \
//     --destination <folder>

/// What is on screen and what last happened, in a few words, for the stall log.
@MainActor
enum StallContext {
    private(set) static var screen = "launch"
    private static var event = ""
    private static var eventAt: CFTimeInterval = 0

    static func show(_ screen: String) { self.screen = screen }

    static func note(_ event: String) {
        self.event = event
        eventAt = CACurrentMediaTime()
    }

    /// The screen, and the last event when it was within the three seconds before `time`.
    static func describe(endingAt time: CFTimeInterval) -> (screen: String, event: String) {
        let age = time - eventAt
        return (screen, !event.isEmpty && age < 3 ? "\(event) +\(Int(age * 1000)) ms" : "")
    }
}

/// What iOS changed around the app since the last stall: every page redraws when the window's traits change, and a hot
/// phone dims its screen by itself. Compared at stalls only, so it costs nothing in between.
@MainActor
enum StallSurroundings {
    private static var traits: UITraitCollection?
    private static var brightness: CGFloat = -1
    private static var headroom: CGFloat = -1
    private static var orientation: UIInterfaceOrientation = .unknown

    static func changes() -> String {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene, let window = scene.keyWindow
        else { return "" }
        var found: [String] = []
        if let traits {
            let changed = window.traitCollection.changedTraits(from: traits)
            if !changed.isEmpty { found.append("traits " + changed.map { "\($0)" }.sorted().joined(separator: ",")) }
        }
        traits = window.traitCollection
        let screen = scene.screen
        if abs(screen.brightness - brightness) > 0.001 { found.append("brightness \(rounded(screen.brightness))") }
        brightness = screen.brightness
        if abs(screen.currentEDRHeadroom - headroom) > 0.01 {
            found.append("headroom \(rounded(screen.currentEDRHeadroom))")
        }
        headroom = screen.currentEDRHeadroom
        let now = scene.effectiveGeometry.interfaceOrientation
        if now != orientation { found.append("orientation \(now.rawValue)") }
        orientation = now
        return found.joined(separator: "; ")
    }

    private static func rounded(_ value: CGFloat) -> String { String(format: "%.3f", Double(value)) }
}

struct StallRecord: Identifiable, Sendable {
    let id = UUID()
    let date: Date
    let milliseconds: Int
    let screen: String
    let event: String
}

/// Times every turn of the main run loop, wake to sleep, and keeps the long ones.
@MainActor
@Observable
final class StallRecorder {
    static let shared = StallRecorder()
    /// Six frames at 120 a second. Shorter turns are counted, not listed.
    static let threshold: CFTimeInterval = 0.05

    /// Newest first, 200 at most.
    private(set) var recent: [StallRecord] = []
    private(set) var countSinceLaunch = 0
    private(set) var longestSinceLaunch = 0
    @ObservationIgnored private var observers: [CFRunLoopObserver] = []
    @ObservationIgnored private var turnStarted: CFTimeInterval = 0
    @ObservationIgnored private let logger = Logger(subsystem: "me.joshpatra.songbird", category: "stall")

    func start() {
        guard observers.isEmpty else { return }
        recent = StallLogFile.newest(200)
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, .min) {
            _, _ in
            MainActor.assumeIsolated {
                StallRecorder.shared.turnStarted = CACurrentMediaTime()
                StallStacks.turnBegan()
            }
        }
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) {
            _, _ in
            MainActor.assumeIsolated { StallRecorder.shared.endTurn() }
        }
        for observer in [wake, sleep].compactMap({ $0 }) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
        // A turn cut in two by the app leaving the screen is not a stall.
        for name in [UIApplication.willResignActiveNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    StallRecorder.shared.turnStarted = 0
                    StallStacks.turnEnded(stall: nil)
                }
            }
        }
        StallStacks.startIfRequested()
        DrawWaits.startIfRequested()
    }

    func clear() {
        recent = []
        countSinceLaunch = 0
        longestSinceLaunch = 0
        StallLogFile.clear()
    }

    private func endTurn() {
        var stall: String?
        defer { StallStacks.turnEnded(stall: stall) }
        guard turnStarted > 0 else { return }
        let now = CACurrentMediaTime()
        let busy = now - turnStarted
        turnStarted = 0
        // Longer than ten seconds is the app having been asleep, not at work.
        guard busy >= Self.threshold, busy < 10, UIApplication.shared.applicationState == .active else { return }
        let context = StallContext.describe(endingAt: now - busy)
        let surroundings = StallSurroundings.changes()
        let record = StallRecord(
            date: Date(timeIntervalSinceNow: -busy), milliseconds: Int(busy * 1000), screen: context.screen,
            event: [context.event, surroundings].filter { !$0.isEmpty }.joined(separator: "; ")
        )
        countSinceLaunch += 1
        longestSinceLaunch = max(longestSinceLaunch, record.milliseconds)
        recent.insert(record, at: 0)
        if recent.count > 200 { recent.removeLast(recent.count - 200) }
        logger.log(
            "stall \(record.milliseconds) ms on \(record.screen, privacy: .public) \(record.event, privacy: .public)")
        StallLogFile.append(record)
        stall = StallLogFile.line(record)
    }
}

/// The stall log on disk: one line a stall, tab-separated (time, milliseconds, screen, event).
enum StallLogFile {
    private static let queue = DispatchQueue(label: "me.joshpatra.songbird.stall-log", qos: .utility)
    private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let limit = 400_000

    static let directory = DiagnosticsFolder.url

    static var url: URL { directory.appendingPathComponent("stalls.log") }

    /// A stall's line, without its line end.
    static func line(_ record: StallRecord) -> String {
        "\(record.date.formatted(style))\t\(record.milliseconds)\t\(record.screen)\t\(record.event)"
    }

    static func append(_ record: StallRecord) {
        let line = line(record) + "\n"
        queue.async {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                let size = (try? handle.seekToEnd()) ?? 0
                try? handle.write(contentsOf: data)
                // Over the limit the older half goes.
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

    /// The newest `count` stalls on file, newest first.
    static func newest(_ count: Int) -> [StallRecord] {
        queue.sync {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").suffix(count).reversed().compactMap { line in
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 4, let date = try? Date(parts[0], strategy: style), let ms = Int(parts[1]) else {
                    return nil
                }
                return StallRecord(date: date, milliseconds: ms, screen: parts[2], event: parts[3])
            }
        }
    }

    static func clear() {
        queue.async { try? FileManager.default.removeItem(at: url) }
    }
}

/// Keeps what iOS reports about the app through MetricKit, as it arrives (about once a day): metrics with the
/// hitch time ratios, and diagnostics with a call stack for every hang.
final class MetricPayloadKeeper: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = MetricPayloadKeeper()
    private let logger = Logger(subsystem: "me.joshpatra.songbird", category: "metrics")
    private let started = OSAllocatedUnfairLock(initialState: false)

    func start() {
        let isFirst = started.withLock { started in
            defer { started = true }
            return !started
        }
        if isFirst { MXMetricManager.shared.add(self) }
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            if let animation = payload.animationMetrics {
                logger.log(
                    "hitch time ratio \(animation.hitchTimeRatio.value, privacy: .public), scrolling \(animation.scrollHitchTimeRatio.value, privacy: .public)"
                )
            }
            save(payload.jsonRepresentation(), named: "metrics")
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            logger.log("diagnostics: \(payload.hangDiagnostics?.count ?? 0, privacy: .public) hangs")
            save(payload.jsonRepresentation(), named: "diagnostics")
        }
    }

    private func save(_ json: Data, named name: String) {
        let directory = StallLogFile.directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Date().formatted(
            .iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        try? json.write(
            to: directory.appendingPathComponent("\(name)-\(stamp)-\(UUID().uuidString.prefix(4)).json"),
            options: .atomic)
        // The newest thirty of each kind are plenty.
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix(name + "-") }.sorted()
        for old in files.dropLast(30) { try? FileManager.default.removeItem(at: directory.appendingPathComponent(old)) }
    }

    /// How many reports of each kind are on file.
    static func fileCounts() -> (metrics: Int, diagnostics: Int) {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: StallLogFile.directory.path)) ?? []
        return (files.count { $0.hasPrefix("metrics-") }, files.count { $0.hasPrefix("diagnostics-") })
    }
}

/// Names the screen and the player's changes for the stall log, from a view of its own so nothing else redraws.
struct StallContextWatcher: View {
    let player: PlayerController
    let tab: String
    let routers: [BrowseRouter]
    let showsNowPlaying: Bool

    var body: some View {
        // How many pages are pushed in each tab, read here so only this view follows the navigation.
        let depth = routers.map(\.path.count).reduce(0, +)
        Color.clear
            .onChange(of: tab, initial: true) { name() }
            .onChange(of: depth) { name() }
            .onChange(of: showsNowPlaying) { _, isOpen in
                name()
                StallContext.note(isOpen ? "player opened" : "player closed")
            }
            .onChange(of: player.currentTrack?.id) { StallContext.note("song changed") }
            .onChange(of: DownloadManager.shared.networkChanges) { StallContext.note("network changed") }
            .task {
                StallRecorder.shared.start()
                MetricPayloadKeeper.shared.start()
            }
    }

    private func name() {
        let depth = routers.map(\.path.count).reduce(0, +)
        StallContext.show(showsNowPlaying ? "Now Playing" : depth > 0 ? "\(tab), \(depth) pushed" : tab)
        StallContext.note("screen changed")
    }
}

/// Settings › Test tuning: the stalls since launch, the newest on file, and the log to send.
struct StallLogSection: View {
    @State private var recorder = StallRecorder.shared
    @State private var reports = MetricPayloadKeeper.fileCounts()
    @AppStorage(StallStacks.defaultsKey) private var recordsStacks = false

    var body: some View {
        SettingsSection(title: "Stalls (main thread busy over 50 ms)") {
            SettingsValueRow(title: "Since launch", value: "\(recorder.countSinceLaunch)")
            SettingsDivider()
            SettingsValueRow(title: "Longest since launch", value: "\(recorder.longestSinceLaunch) ms")
            SettingsDivider()
            SettingsValueRow(
                title: "iOS reports on file", value: "\(reports.metrics) metrics, \(reports.diagnostics) diagnostics")
            SettingsDivider()
            // What the app was doing during each stall, for whoever reads the log (`StallStacks`).
            Toggle(isOn: $recordsStacks) {
                Text(verbatim: "Also record what the app was doing (from the next launch)")
                    .font(.subheadline)
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            ForEach(recorder.recent.prefix(15)) { record in
                SettingsDivider()
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(record.milliseconds) ms · \(record.screen)")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    Text(verbatim: "\(record.date.formatted(date: .abbreviated, time: .standard))  \(record.event)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            SettingsDivider()
            HStack(spacing: 12) {
                ShareLink(item: StallLogFile.url) {
                    Text(verbatim: "Share the log").frame(minHeight: 44)
                }
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    recorder.clear()
                } label: {
                    Text(verbatim: "Clear").frame(minWidth: 44, minHeight: 44)
                }
            }
            .padding(.horizontal, 14)
        }
    }
}
#endif
