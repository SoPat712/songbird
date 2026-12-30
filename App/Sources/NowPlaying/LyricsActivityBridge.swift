import ActivityKit
import DesignSystem
import Foundation
import ImageIO
import LyricsKit
import OSLog
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import Synchronization
import UIKit
import UniformTypeIdentifiers

/// The playing song's lyric on the Lock Screen, in the Dynamic Island, on the car's Dashboard and on the Apple Watch.
/// One Live Activity follows a listening session: iOS lets an app start one only while the app is open, on the phone
/// or in the car, so it changes with each song instead of ending and starting again, and shows the song itself while a
/// song has no timed lyrics. It is updated only when what it shows changes (a new line, a break, a new song, play or pause, a
/// seek), at the moment the line changes on the player's own lyrics clock, so it costs nothing between lines.
@MainActor
final class LyricsActivityBridge {
    /// The running session's bridge, which Settings turns on and off.
    private(set) static weak var current: LyricsActivityBridge?

    /// Paused this long, the lyric goes (`LyricsActivityPlan` has the timing).
    static let pausedLimit = LyricsActivityPlan.pausedLimit

    private static let log = Logger(subsystem: "me.joshpatra.songbird", category: "lyrics-activity")

    fileprivate let player: PlayerController
    private let accounts: AccountManager
    fileprivate let lyrics: PlayingLyrics
    fileprivate let translations = LyricsActivityTranslations()
    private let followed = ObservedValue<Key>()
    private var activity: Activity<LyricsActivityAttributes>?
    private var shown: (state: LyricsActivityAttributes.ContentState, staleDate: Date?)?
    private var nextTask: Task<Void, Never>?
    private var updates: Task<Void, Never>?
    private var stateTask: Task<Void, Never>?
    private var pausedEnd: Task<Void, Never>?
    private let timelines = MiniPlayerLyricsTimelineCache()
    /// The listener swiped the lyric away: none again until the music stops or Songbird is opened anew.
    private var dismissedByListener = false
    private var activeObservers: [any NSObjectProtocol] = []
    /// The covers written for the lyric, by song: the playing one and the last.
    private var covers: [String: String] = [:]
    private var coverTask: Task<Void, Never>?
    private var coverSongID: String?
    /// When a song's cover last failed: tried again a minute later at the soonest, not at every line change (offline,
    /// a cover that can't be read would otherwise be asked for every two or three seconds).
    private var coverFailures: [String: ContinuousClock.Instant] = [:]
    /// Why the last start didn't happen, logged once until it changes.
    private var lastHeldStart: String?
    private var car: CarPresence?
    /// The song iOS refused to start one for: asked again with the next song or once Songbird is opened, not at every
    /// line.
    private var refusedSongID: String?

    init(accounts: AccountManager, player: PlayerController, lyrics: PlayingLyrics) {
        self.accounts = accounts
        self.player = player
        self.lyrics = lyrics
        Self.current = self
        lyrics.needs.append { [weak self] in self?.isOn == true }
        adoptRunningActivity()
        car = CarPresence { [weak self] in self?.carChanged() }
        follow()
        // The car's screen opens as a scene of its own, with the phone locked.
        activeObservers = [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refusedSongID = nil
                    self?.refresh()
                }
            }
        }
    }

    private func follow() {
        followed.start { [unowned self] in
            Key(bridge: self)
        } changed: { [unowned self] old, new in
            // The music stopped: a lyric swiped away comes back with the next.
            if old?.trackID != nil, new.trackID == nil { dismissedByListener = false }
            refresh()
        }
    }

    /// The setting was switched.
    func settingChanged() {
        dismissedByListener = false
        refresh()
    }

    /// CarPlay was connected or left. Each drive starts anew: a lyric swiped away on the last one comes back.
    private func carChanged() {
        Self.diag("event=car connected=\(car?.isConnected == true)")
        guard LyricsCardSetting.saved() == .inCar else { return }
        refusedSongID = nil
        dismissedByListener = false
        refresh()
    }

    private var isOn: Bool { LyricsCardSetting.saved().shows(isInCar: car?.isConnected == true) }

    // MARK: What it shows

    private func refresh() {
        nextTask?.cancel()
        nextTask = nil
        guard isOn, lyrics.isSupported, let track = player.currentTrack else {
            translations.follow(nil, accounts: accounts)
            end()
            return
        }
        lyrics.loadIfMissing()
        let isPlaying = player.isPlaying
        let lyrics = self.lyrics.lyrics
        translations.follow(translated(lyrics, of: track.id), accounts: accounts)
        let plan = LyricsActivityPlan.make(
            position: player.lyricsClock.position(at: PlaybackTimingAnchor.currentHostTime), isPlaying: isPlaying,
            rate: player.timingAnchor.rate, duration: player.duration,
            timeline: lyrics.map { timelines.timeline(for: $0) }, translations: translations.lines
        )
        let moment = plan.moment
        prepareCover(for: track)
        let state = LyricsActivityAttributes.ContentState(
            songID: track.id, title: MediaTitleFormatting.song(track.title),
            artist: MediaTitleFormatting.artist(track.artist), line: moment.line, next: moment.next,
            translation: moment.translation, isBreak: moment.isBreak, isPlaying: isPlaying, coverFile: covers[track.id]
        )
        show(state, staleDate: Date.now.addingTimeInterval(plan.staleAfter))
        schedulePausedEnd(isPlaying: isPlaying)
        guard let wait = plan.wakeIn else { return }
        Self.log.debug("event=next in=\(wait, format: .fixed(precision: 2), privacy: .public)")
        nextTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            self?.refresh()
        }
    }

    /// What to translate: the timed lyrics, while Translate Lyrics is on.
    private func translated(_ lyrics: Lyrics?, of songID: String) -> LyricsActivityTranslations.Subject? {
        guard UserDefaults.standard.bool(forKey: LyricsActivityTranslations.settingKey), let lyrics,
            lyrics.timing != .plain
        else { return nil }
        return LyricsActivityTranslations.Subject(
            songID: songID, accountID: accounts.currentAccountId, lyrics: lyrics,
            isOffline: OfflinePages.isOffline(accounts: accounts))
    }

    /// Open on the phone or in the car.
    private static var isOpen: Bool {
        UIApplication.shared.applicationState == .active
            || UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
    }

    private func show(_ state: LyricsActivityAttributes.ContentState, staleDate: Date?) {
        if let activity, activity.activityState == .active || activity.activityState == .stale {
            // The same state is sent again only when playing moved its stale time (a seek): paused, it keeps the
            // stale time it was paused with.
            if let shown, shown.state == state {
                let staleMoved =
                    state.isPlaying
                    && abs((shown.staleDate ?? .distantPast).timeIntervalSince(staleDate ?? .distantPast)) > 5
                if !staleMoved { return }
            }
            shown = (state, staleDate)
            Self.log.notice(
                "event=update kind=\(Self.kind(state), privacy: .public) playing=\(state.isPlaying, privacy: .public)")
            Self.diag(
                "event=update kind=\(Self.kind(state)) playing=\(state.isPlaying) cover=\(state.coverFile != nil) app=\(Self.appState)"
            )
            let content = ActivityContent(state: state, staleDate: staleDate)
            // In order: two changes close together must reach the Lock Screen as they happened. One update that never
            // returned held every later one before (the lyric stopped moving), so a link waits for the
            // one before it for two seconds at most.
            let previous = updates
            let id = activity.id
            updates = Task {
                if let previous { await Self.wait(for: previous, atMost: 2) }
                let started = ContinuousClock.now
                await Self.send(content, to: id)
                let took = started.duration(to: .now)
                if took > .seconds(1) { Self.diag("event=slow-update took=\(took)") }
            }
            return
        }
        // None is showing: start one. iOS allows that only with the app open, and only while music plays.
        activity = nil
        let held =
            !state.isPlaying
            ? "paused"
            : dismissedByListener
                ? "swiped-away"
                : !Self.isOpen
                    ? "app-not-open"
                    : !ActivityAuthorizationInfo().areActivitiesEnabled
                        ? "live-activities-off" : refusedSongID == state.songID ? "refused" : nil
        if let held {
            if held != lastHeldStart { Self.diag("event=start-held why=\(held)") }
            lastHeldStart = held
            return
        }
        lastHeldStart = nil
        do {
            let started = try Activity.request(
                attributes: LyricsActivityAttributes(), content: ActivityContent(state: state, staleDate: staleDate),
                pushType: nil
            )
            activity = started
            shown = (state, staleDate)
            watch(started)
            Self.log.notice("event=start kind=\(Self.kind(state), privacy: .public)")
            Self.diag("event=start kind=\(Self.kind(state)) cover=\(state.coverFile != nil) app=\(Self.appState)")
        } catch {
            Self.log.error("event=start-failed error=\(String(describing: error), privacy: .public)")
            Self.diag("event=start-failed app=\(Self.appState) error=\(error)")
            refusedSongID = state.songID
        }
    }

    /// Paused for long, the lyric goes; playing again in the app brings it back.
    private func schedulePausedEnd(isPlaying: Bool) {
        if isPlaying {
            pausedEnd?.cancel()
            pausedEnd = nil
            return
        }
        guard pausedEnd == nil else { return }
        pausedEnd = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.pausedLimit)) } catch { return }
            guard let self, !self.player.isPlaying else { return }
            self.pausedEnd = nil
            self.end()
        }
    }

    private func end() {
        nextTask?.cancel()
        nextTask = nil
        pausedEnd?.cancel()
        pausedEnd = nil
        stateTask?.cancel()
        stateTask = nil
        shown = nil
        guard let activity else { return }
        self.activity = nil
        Self.log.notice("event=end")
        Self.diag("event=end")
        let previous = updates
        let id = activity.id
        updates = Task {
            // An update that never returns must not keep the lyric on the Lock Screen after it was turned off.
            if let previous { await Self.wait(for: previous, atMost: 2) }
            await Self.end(id)
        }
    }

    // MARK: The cover

    /// Writes the song's cover for the lyric once: 144 pixels, a few kilobytes, in the shared caches (`LyricsActivityFiles`).
    /// The state names it as soon as it's there, and the next update shows it.
    private func prepareCover(for track: PlayableTrack) {
        guard covers[track.id] == nil, coverSongID != track.id, let url = track.artworkURL else { return }
        if let failed = coverFailures[track.id], failed.duration(to: .now) < .seconds(60) { return }
        coverSongID = track.id
        coverTask?.cancel()
        let name = LyricsActivityFiles.coverName(for: track.id)
        coverTask = Task { [weak self] in
            let image = try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: Self.coverPixels)
            guard !Task.isCancelled else { return }
            let bytes = await Task.detached(priority: .utility) { image.flatMap { Self.writeCover($0, named: name) } }
                .value
            guard let self, !Task.isCancelled, self.coverSongID == track.id else { return }
            self.coverSongID = nil
            guard let bytes else {
                Self.diag("event=cover-failed loaded=\(image != nil)")
                self.coverFailures = self.coverFailures.filter { $0.value.duration(to: .now) < .seconds(60) }
                self.coverFailures[track.id] = .now
                return
            }
            self.coverFailures[track.id] = nil
            // The playing song's and the last one's, which an update on its way may still name.
            self.covers = self.covers.filter { $0.key == self.player.currentTrack?.id }.merging([track.id: name]) { $1 }
            Self.removeCovers(except: Set(self.covers.values))
            Self.diag("event=cover-written bytes=\(bytes)")
            if self.player.currentTrack?.id == track.id { self.refresh() }
        }
    }

    nonisolated static let coverPixels = 144

    /// A square JPEG at the cover's size; returns its bytes, nil if it couldn't be written.
    private nonisolated static func writeCover(_ image: CGImage, named name: String) -> Int? {
        guard let url = LyricsActivityFiles.cover(named: name), let folder = LyricsActivityFiles.folder else {
            return nil
        }
        let side = coverPixels
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        // Filled, centred: a cover that isn't square is cropped as the views show it.
        let scale = CGFloat(side) / CGFloat(min(image.width, image.height))
        let drawn = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.draw(
            image,
            in: CGRect(
                x: (CGFloat(side) - drawn.width) / 2, y: (CGFloat(side) - drawn.height) / 2, width: drawn.width,
                height: drawn.height
            ))
        guard let square = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, square, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Readable while the phone is locked after its first unlock: the Lock Screen draws it.
            try (data as Data).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return data.length
        } catch {
            return nil
        }
    }

    private nonisolated static func removeCovers(except kept: Set<String>) {
        guard let folder = LyricsActivityFiles.folder,
            let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        else { return }
        for name in names where name.hasPrefix("cover-") && !kept.contains(name) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    // MARK: Logs

    /// The shared log on the phone (`LyricsActivityFiles.log`), which `devicectl` can copy off.
    private nonisolated static func diag(_ line: String) {
        LyricsActivityFiles.log(line, from: "app")
    }

    private static var appState: String {
        switch UIApplication.shared.applicationState {
        case .active: "open"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "other"
        }
    }

    /// Waits for `task`, but no longer than `seconds`.
    private nonisolated static func wait(for task: Task<Void, Never>, atMost seconds: Double) async {
        let gate = ResumeOnce()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            gate.hold(continuation)
            Task {
                await task.value
                gate.resume()
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if gate.resume() { diag("event=update-waited-out seconds=\(seconds)") }
            }
        }
    }

    /// What a state shows, for the log: never the words themselves.
    private static func kind(_ state: LyricsActivityAttributes.ContentState) -> String {
        state.line != nil ? "line" : state.isBreak ? "break" : "song"
    }

    // An activity isn't Sendable, so the work leaves the main actor with its id and finds it there.
    private nonisolated static func send(
        _ content: ActivityContent<LyricsActivityAttributes.ContentState>, to id: String
    ) async {
        await Activity<LyricsActivityAttributes>.activities.first { $0.id == id }?.update(content)
    }

    private nonisolated static func end(_ id: String) async {
        await Activity<LyricsActivityAttributes>.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
    }

    // MARK: Activities iOS already shows

    /// One left from an earlier run of the app is taken over (it can't be started again with the app in the
    /// background); any others go.
    private func adoptRunningActivity() {
        let running = Activity<LyricsActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
        activity = running.first
        if let activity { watch(activity) }
        for extra in running.dropFirst() {
            let id = extra.id
            Task { await Self.end(id) }
        }
    }

    /// The listener can swipe the lyric away on the Lock Screen; it then stays away for this session.
    private func watch(_ watched: Activity<LyricsActivityAttributes>) {
        stateTask?.cancel()
        stateTask = Task { [weak self] in
            for await state in watched.activityStateUpdates {
                guard let self, self.activity?.id == watched.id else { return }
                Self.diag("event=state \(state)")
                switch state {
                case .dismissed:
                    self.dismissedByListener = true
                    self.activity = nil
                    self.shown = nil
                case .ended:
                    self.activity = nil
                    self.shown = nil
                default:
                    break
                }
            }
        }
    }
}

/// Everything the lyric depends on, read through Observation so a change reaches the bridge with the app in the
/// background (the Lock Screen's whole point), not only when a screen redraws.
private struct Key: Equatable {
    let trackID: String?
    let title: String?
    let artist: String?
    let isPlaying: Bool
    let status: PlaybackStatus
    let seekRevision: Int
    let playbackID: UUID
    let anchor: PlaybackTimingAnchor
    let offset: TimeInterval
    let lyrics: Lyrics?
    let showsLyrics: Bool
    let translations: [Int: String]

    @MainActor
    init(bridge: LyricsActivityBridge) {
        let player = bridge.player
        trackID = player.currentTrack?.id
        title = player.currentTrack?.title
        artist = player.currentTrack?.artist
        isPlaying = player.isPlaying
        status = player.status
        seekRevision = player.seekRevision
        playbackID = player.playbackID
        anchor = player.lyricsClock.anchor
        offset = player.lyricsClock.offset
        lyrics = bridge.lyrics.lyrics
        showsLyrics = bridge.lyrics.isSupported
        translations = bridge.translations.lines
    }
}

/// Resumes a continuation once, from whichever of two tasks gets there first.
private final class ResumeOnce: Sendable {
    private let continuation = Mutex<CheckedContinuation<Void, Never>?>(nil)

    func hold(_ waiting: CheckedContinuation<Void, Never>) {
        continuation.withLock { $0 = waiting }
    }

    /// Whether this call was the one that resumed it.
    @discardableResult
    func resume() -> Bool {
        guard
            let waiting = continuation.withLock({ value -> CheckedContinuation<Void, Never>? in
                defer { value = nil }
                return value
            })
        else { return false }
        waiting.resume()
        return true
    }
}
