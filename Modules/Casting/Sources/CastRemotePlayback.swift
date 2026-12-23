import CastKit
import Foundation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels

@MainActor
final class CastRemotePlayback: RemotePlaybackTarget {
    let deviceName: String
    var onUpdate: (@MainActor (RemotePlaybackState) -> Void)?
    var onDisconnect: (@MainActor () -> Void)?
    var onStop: (@MainActor () -> Void)?
    var onFailure: (@MainActor () -> Void)?
    /// A command was given while the connection was gone; it goes out once there is one again.
    var onWaitingCommand: (@MainActor () -> Void)?
    var onVolumeChange: (@MainActor (Float?) -> Void)?

    private var session: any CastPlaybackSession
    private let makeMedia: @Sendable (PlayableTrack) async throws -> CastMedia
    private var queue: RemotePlaybackQueue?
    private var loadedEntries: [UUID] = []
    /// Every queue the receiver was given; without a connection it plays on with the last one that reached it.
    private var sentRevisions: Set<UUID> = []
    private var loadTask: Task<Void, Never>?
    private var appendTask: Task<Void, Never>?
    private var commandTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var receiverTask: Task<Void, Never>?
    private var volumeTask: Task<Void, Never>?
    private var mediaStatus: CastMediaStatus?
    private var statusTime = ContinuousClock.now
    private var volume: Float?
    private var deviceVolume: Double?
    private var originalDeviceVolume: Double?
    private var awaitingLoad = false
    private var appending = false
    private var stopped = false
    private var suspended = false
    private var wantsPlayback = false
    private var pendingPlayIntent: Bool?
    private var pendingPosition: TimeInterval?
    private var pendingSeek: TimeInterval?
    /// The song `pendingSeek` was for, once the receiver has said which one plays.
    private var pendingSeekEntry: UUID?
    /// When the receiver answered `pendingSeek`. A converted song can't be moved in: the receiver answers and plays on
    /// where it was.
    private var seekAnswered: ContinuousClock.Instant?
    private var lastState: RemotePlaybackState?
    /// The queue whose end was reported: the receiver repeats its last state until something else is loaded.
    private var endedRevision: UUID?
    /// Whether the receiver has played any of Songbird's songs. Before that, a failure means it can't reach the
    /// server; after it, that it can't play this one song.
    private var hasPlayed = false
    private var failureReported = false

    convenience init(session: any CastPlaybackSession, deviceName: String, connection: JellyfinConnection) {
        self.init(session: session, deviceName: deviceName, musicConnection: MusicAccountConnection(connection))
    }

    convenience init(session: any CastPlaybackSession, deviceName: String, musicConnection: MusicAccountConnection) {
        let streams = CastStreamBuilder(musicConnection: musicConnection)
        self.init(session: session, deviceName: deviceName) { track in
            let stream = try await streams.stream(for: track)
            return CastMedia(
                contentID: stream.url.absoluteString,
                contentType: stream.contentType, title: track.title, artist: track.artist,
                album: track.album, images: try streams.artworkURL(for: track).map { [$0] } ?? [],
                duration: track.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            )
        }
    }

    init(
        session: any CastPlaybackSession, deviceName: String,
        makeMedia: @escaping @Sendable (PlayableTrack) async throws -> CastMedia
    ) {
        self.session = session
        self.deviceName = deviceName
        self.makeMedia = makeMedia
        observeSession()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.captureState()
            }
        }
    }

    deinit {
        loadTask?.cancel()
        appendTask?.cancel()
        commandTask?.cancel()
        progressTask?.cancel()
        statusTask?.cancel()
        receiverTask?.cancel()
        volumeTask?.cancel()
    }

    func load(_ queue: RemotePlaybackQueue) {
        guard !stopped else { return }
        let previousLoad = loadTask
        let previousAppend = appendTask
        let previousCommand = commandTask
        previousLoad?.cancel()
        previousAppend?.cancel()
        previousCommand?.cancel()
        appending = false
        awaitingLoad = true
        endedRevision = nil
        failureReported = false
        self.queue = queue
        mediaStatus = nil
        lastState = nil
        wantsPlayback = queue.isPlaying
        pendingPlayIntent = queue.isPlaying
        pendingPosition = queue.position
        pendingSeek = nil
        loadedEntries = []
        guard !suspended else {
            onWaitingCommand?()
            return
        }
        let entries = Array(queue.entries.prefix(queue.repeatMode == .one ? 1 : 11))
        let session = session
        loadTask = Task { [weak self] in
            await previousLoad?.value
            await previousAppend?.value
            await previousCommand?.value
            guard let self else { return }
            do {
                guard !entries.isEmpty else {
                    // A speaker chosen before anything was played has nothing to stop, and says so with an error.
                    try? await session.stop()
                    guard self.queue?.revision == queue.revision, !self.stopped else { return }
                    self.awaitingLoad = false
                    return
                }
                let items = try await self.makeItems(
                    entries, revision: queue.revision, initialAutoplay: self.wantsPlayback)
                try Task.checkCancellation()
                guard self.queue?.revision == queue.revision, !self.stopped else { return }
                let start = self.pendingPosition ?? queue.position
                self.pendingPosition = nil
                self.loadedEntries = entries.map(\.id)
                self.sentRevisions.insert(queue.revision)
                try await session.loadQueue(items, startIndex: 0, currentTime: start)
                try Task.checkCancellation()
                guard self.queue?.revision == queue.revision, !self.stopped else { return }
                self.awaitingLoad = false
                if let position = self.pendingPosition {
                    self.pendingPosition = nil
                    self.seek(to: position)
                } else {
                    self.sendPlayIntent()
                }
                self.captureState()
                if let latest = self.queue { self.updateQueue(latest) }
            } catch is CancellationError {
            } catch {
                guard self.queue?.revision == queue.revision, !Task.isCancelled, !self.suspended else { return }
                if case CastError.requestFailed = error, self.hasPlayed, let entry = entries.first {
                    self.awaitingLoad = false
                    self.reportEnding(.failed, entryID: entry.id, of: queue)
                } else {
                    self.fail()
                }
            }
        }
    }

    func updateQueue(_ queue: RemotePlaybackQueue) {
        guard !stopped, self.queue?.revision == queue.revision else { return }
        self.queue = queue
        guard !suspended, queue.repeatMode != .one, !awaitingLoad, !appending,
            let currentID = lastState?.entryID ?? queue.entries.first?.id,
            let currentIndex = loadedEntries.firstIndex(of: currentID),
            loadedEntries.count - currentIndex - 1 < 20,
            let lastID = loadedEntries.last,
            let lastIndex = queue.entries.firstIndex(where: { $0.id == lastID })
        else { return }
        let additions = Array(queue.entries.dropFirst(lastIndex + 1).prefix(10))
        guard !additions.isEmpty else { return }
        appending = true
        let session = session
        appendTask = Task { [weak self] in
            guard let self else { return }
            do {
                let items = try await self.makeItems(additions, revision: queue.revision)
                try Task.checkCancellation()
                guard self.queue?.revision == queue.revision, !self.stopped else { return }
                do {
                    try await session.insertQueueItems(items)
                } catch let error where Self.leavesTheSpeakerThere(error) {
                    // Whether they arrived isn't known. Sent again they could play twice; missing, the queue ends
                    // where they would have come, and the player loads the next song.
                }
                try Task.checkCancellation()
                guard self.queue?.revision == queue.revision, !self.stopped else { return }
                self.loadedEntries.append(contentsOf: additions.map(\.id))
                self.appending = false
                if let latest = self.queue { self.updateQueue(latest) }
            } catch is CancellationError {
            } catch {
                guard self.queue?.revision == queue.revision, !Task.isCancelled, !self.suspended else { return }
                self.appending = false
                await self.failUnlessEnded(error, revision: queue.revision)
            }
        }
    }

    func play() {
        wantsPlayback = true
        pendingPlayIntent = true
        sendPlayIntent()
        if suspended { onWaitingCommand?() }
    }

    func pause() {
        wantsPlayback = false
        pendingPlayIntent = false
        sendPlayIntent()
        if suspended { onWaitingCommand?() }
    }

    private func sendPlayIntent() {
        guard !stopped, !suspended, !awaitingLoad, let revision = queue?.revision else { return }
        let playing = wantsPlayback
        enqueue { [weak self] session in
            if playing { try await session.play() } else { try await session.pause() }
            guard let self, self.queue?.revision == revision else { return }
            self.captureState()
        }
    }

    func seek(to seconds: TimeInterval) {
        guard !stopped, seconds.isFinite, seconds >= 0, let revision = queue?.revision else { return }
        pendingSeek = seconds
        seekAnswered = nil
        pendingSeekEntry = lastState.flatMap { $0.revision == revision ? $0.entryID : nil }
        guard !awaitingLoad, !suspended else {
            pendingPosition = seconds
            if suspended { onWaitingCommand?() }
            return
        }
        let playing = wantsPlayback
        enqueue { [weak self] session in
            try await session.seek(to: seconds, resumeState: playing ? .play : .pause)
            guard let self, self.queue?.revision == revision else { return }
            if self.pendingSeek == seconds { self.seekAnswered = .now }
            self.captureState()
        }
    }

    func setVolume(_ volume: Float, rampDuration: TimeInterval) {
        guard !stopped, !suspended else { return }
        volumeTask?.cancel()
        let target = Double(CastStreamVolume.clamped(volume))
        // A fade begun on the speaker's own level ends there too, or the speaker stayed almost silent: between two songs
        // the receiver doesn't say yet that the song has a level of its own.
        let stream = originalDeviceVolume == nil && mediaStatus?.supportsStreamVolume == true
        if !stream, originalDeviceVolume == nil { originalDeviceVolume = deviceVolume }
        // A speaker with an unknown original level could not be restored after fading.
        guard stream || originalDeviceVolume != nil else { return }
        let initial = stream ? Double(self.volume ?? 1) : (deviceVolume ?? originalDeviceVolume ?? 1)
        let final = stream ? target : target * (originalDeviceVolume ?? initial)
        let seconds = rampDuration.isFinite ? min(60, max(0, rampDuration)) : 0
        let session = session
        volumeTask = Task { [weak self] in
            let steps = seconds > 0 ? max(1, Int((seconds * 5).rounded(.up))) : 1
            do {
                for step in 1...steps {
                    if seconds > 0 { try await Task.sleep(for: .seconds(seconds / Double(steps))) }
                    try Task.checkCancellation()
                    let level = initial + (final - initial) * Double(step) / Double(steps)
                    if stream { try await session.setStreamVolume(level) } else { try await session.setVolume(level) }
                    guard let self, !self.stopped else { return }
                    if stream { self.updateVolume(Float(level)) } else { self.deviceVolume = level }
                }
                if !stream, target == 1 { self?.originalDeviceVolume = nil }
            } catch is CancellationError {
            } catch {
                guard let self else { return }
                await self.failUnlessEnded(error, revision: self.queue?.revision)
            }
        }
    }

    func stop() {
        guard !stopped else { return }
        let session = session
        let restore = originalDeviceVolume
        let fade = volumeTask
        let loading = loadTask
        let appending = appendTask
        let command = commandTask
        detach()
        Task { [self] in
            await fade?.value
            await loading?.value
            await appending?.value
            await command?.value
            try? await session.stop()
            if let restore { try? await session.setVolume(restore) }
            onStop?()
        }
    }

    func detach() {
        stopped = true
        loadTask?.cancel()
        appendTask?.cancel()
        commandTask?.cancel()
        progressTask?.cancel()
        statusTask?.cancel()
        receiverTask?.cancel()
        volumeTask?.cancel()
        updateVolume(nil)
    }

    func sessionEnded() {
        captureState()
        // The playback goes back paused, also when the receiver hadn't said anything about the latest queue yet: the
        // iPhone started playing out loud after a skip. A queue that has ended stays ended.
        if let queue, lastState?.ending != .finished, let entryID = lastState?.entryID ?? queue.entries.first?.id {
            onUpdate?(
                RemotePlaybackState(
                    revision: queue.revision, entryID: entryID,
                    position: lastState?.position ?? pendingPosition ?? queue.position,
                    duration: lastState?.duration, status: .paused, isPlaying: false
                ))
        }
        detach()
        onDisconnect?()
    }

    func suspendConnection() {
        captureState(extrapolate: false)
        suspended = true
        statusTask?.cancel()
        receiverTask?.cancel()
        loadTask?.cancel()
        appendTask?.cancel()
        commandTask?.cancel()
        volumeTask?.cancel()
    }

    func replaceSession(_ session: any CastPlaybackSession) {
        self.session = session
        suspended = false
        appending = false
        observeSession()
        // Joining a running receiver preserves its queue and current item.
        if awaitingLoad, let queue {
            load(queue)
        } else if let pendingSeek {
            seek(to: pendingSeek)
        } else if pendingPlayIntent != nil {
            sendPlayIntent()
        }
    }

    func canResume(_ status: CastMediaStatus?) -> Bool {
        guard let queue, let status else { return false }
        let item = status.currentItemID.flatMap { id in status.items.first { $0.itemID == id } }
        let data = item?.customData ?? item?.media?.customData ?? status.media?.customData
        guard let revision = data?["revision"].flatMap(UUID.init), let entryID = data?["entryID"].flatMap(UUID.init)
        else { return false }
        // A skip made without the connection never reached the receiver, which still plays an earlier queue. It is
        // Songbird's all the same, and gets the new one as soon as the connection is back.
        if awaitingLoad { return sentRevisions.contains(revision) }
        return revision == queue.revision && loadedEntries.contains(entryID)
    }

    func captureState(extrapolate: Bool = true) {
        guard !stopped, !suspended, !awaitingLoad, let queue, let media = mediaStatus else { return }
        let item = media.currentItemID.flatMap { id in media.items.first { $0.itemID == id } }
        let data = item?.customData ?? item?.media?.customData ?? media.media?.customData
        guard data?["revision"] == queue.revision.uuidString,
            let rawID = data?["entryID"], let entryID = UUID(uuidString: rawID),
            loadedEntries.contains(entryID)
        else { return }
        let duration =
            (item?.media?.duration ?? media.duration).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            ?? queue.entries.first(where: { $0.id == entryID })?.track.duration
        if media.playerState == .idle {
            switch media.idleReason {
            case "FINISHED": reportEnding(.finished, entryID: entryID, of: queue, duration: duration)
            case "CANCELLED": reportEnding(.stopped, entryID: entryID, of: queue, duration: duration)
            case "ERROR":
                if hasPlayed {
                    reportEnding(.failed, entryID: entryID, of: queue, duration: duration)
                } else {
                    fail()
                }
            default: break
            }
            return
        }
        if media.playerState == .playing { hasPlayed = true }
        let status: PlaybackStatus
        switch media.playerState {
        case .playing: status = .playing
        case .buffering: status = .buffering
        case .paused: status = .paused
        case .idle, .loading, .unknown: status = .loading
        }
        if pendingPlayIntent == nil {
            if media.playerState == .playing {
                wantsPlayback = true
            } else if media.playerState == .paused {
                wantsPlayback = false
            }
        }
        if let seekAnswered, seekAnswered.duration(to: .now) > .seconds(3) {
            pendingSeek = nil
            self.seekAnswered = nil
        }
        let elapsed = statusTime.duration(to: .now).components
        let seconds = extrapolate ? Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18 : 0
        let position = pendingSeek ?? (media.currentTime + (media.playerState == .playing ? max(0, seconds) : 0))
        let state = RemotePlaybackState(
            revision: queue.revision, entryID: entryID,
            position: min(duration ?? .greatestFiniteMagnitude, position),
            duration: duration, status: status, isPlaying: wantsPlayback
        )
        lastState = state
        onUpdate?(state)
        if let latest = self.queue { updateQueue(latest) }
    }

    /// Tells the player, once for each queue, that the receiver has nothing loaded any more. The receiver's own time is
    /// often zero by then, so the song stays where it was last seen.
    private func reportEnding(
        _ ending: RemotePlaybackState.Ending, entryID: UUID, of queue: RemotePlaybackQueue,
        duration: TimeInterval? = nil
    ) {
        guard endedRevision != queue.revision else { return }
        endedRevision = queue.revision
        let last = lastState.flatMap { $0.entryID == entryID ? $0 : nil }
        let position = last?.position ?? 0
        let duration = duration ?? last?.duration
        // The song that failed gives way to the next one, which plays if this one was to.
        let isPlaying = ending == .failed && wantsPlayback
        if ending == .stopped { wantsPlayback = false }
        pendingSeek = nil
        let state = RemotePlaybackState(
            revision: queue.revision, entryID: entryID,
            position: ending == .finished ? (duration ?? position) : position, duration: duration,
            status: ending == .finished ? .idle : (isPlaying ? .loading : .paused), isPlaying: isPlaying, ending: ending
        )
        lastState = state
        onUpdate?(state)
    }

    private func observeSession() {
        statusTask?.cancel()
        receiverTask?.cancel()
        let session = session
        statusTask = Task { [weak self] in
            for await status in await session.mediaStatuses() {
                guard !Task.isCancelled, let self, !self.stopped else { return }
                if let status, let revision = self.queue?.revision {
                    let item = status.currentItemID.flatMap { id in status.items.first { $0.itemID == id } }
                    let data = item?.customData ?? item?.media?.customData ?? status.media?.customData
                    if let reported = data?["revision"], reported != revision.uuidString { continue }
                    if let intent = self.pendingPlayIntent,
                        (intent && status.playerState == .playing) || (!intent && status.playerState == .paused)
                    {
                        self.pendingPlayIntent = nil
                    }
                    // Close to the end of a song the receiver can go on to the next before it reports the seek; the
                    // next song then stood still at the old position.
                    let isAnotherSong = self.pendingSeekEntry.map { entry in
                        data?["entryID"].map { $0 != entry.uuidString } ?? false
                    }
                    if let seek = self.pendingSeek, abs(status.currentTime - seek) < 2 || isAnotherSong == true {
                        self.pendingSeek = nil
                    }
                }
                self.mediaStatus = status
                self.statusTime = .now
                self.updateVolume(status?.volume?.level.map { Float($0) })
                if status == nil, !self.suspended, !self.awaitingLoad, let queue = self.queue, let last = self.lastState
                {
                    self.reportEnding(.stopped, entryID: last.entryID, of: queue)
                }
                self.captureState()
            }
        }
        receiverTask = Task { [weak self] in
            for await status in await session.receiverStatuses() {
                guard !Task.isCancelled, let self, !self.stopped else { return }
                self.deviceVolume = status.volume?.level
            }
        }
    }

    private func enqueue(_ operation: @escaping @MainActor (any CastPlaybackSession) async throws -> Void) {
        let previous = commandTask
        let session = session
        let revision = queue?.revision
        commandTask = Task { [weak self] in
            await previous?.value
            for isLastTry in [false, true] {
                guard !Task.isCancelled, let self, !self.stopped, !self.suspended, self.queue?.revision == revision
                else { return }
                do {
                    return try await operation(session)
                } catch is CancellationError {
                    return
                } catch CastError.requestFailed where !isLastTry {
                    // Between two songs a receiver refuses a pause or a seek. It is asked once more.
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                } catch {
                    guard !Task.isCancelled, !self.suspended, self.queue?.revision == revision else { return }
                    return await self.failUnlessEnded(error, revision: revision)
                }
            }
        }
    }

    private func updateVolume(_ volume: Float?) {
        let volume = volume.map(CastStreamVolume.clamped)
        guard self.volume != volume else { return }
        self.volume = volume
        onVolumeChange?(volume)
    }

    /// Whether an error came from a speaker that is still there: it refused a command, or took too long to answer one. A
    /// speaker that has gone falls silent, which the session notices by itself.
    private static func leavesTheSpeakerThere(_ error: any Error) -> Bool {
        switch error as? CastError {
        case .requestFailed, .timedOut: true
        default: false
        }
    }

    /// The last song can end just before a command or an addition for it goes out, and the receiver then has nothing
    /// to use it on. Its own state, on the way here, says so; the connection is fine.
    private func failUnlessEnded(_ error: any Error, revision: UUID?) async {
        if case CastError.requestFailed = error { return dropCommands() }
        if case CastError.timedOut = error {
            // Unanswered, a command is kept to be sent again, should the connection turn out to be gone. That shows by
            // now; a speaker that is still there ignored it.
            Task { [weak self] in
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                guard let self, !self.stopped, !self.suspended, self.queue?.revision == revision else { return }
                self.dropCommands()
            }
            return
        }
        if case CastError.invalidState = error {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard !suspended, queue?.revision == revision, mediaStatus?.playerState != .idle else { return }
        }
        fail()
    }

    /// Lets the receiver's own state show again instead of what it was asked for.
    private func dropCommands() {
        pendingPlayIntent = nil
        pendingSeek = nil
        captureState()
    }

    private func fail() {
        guard !stopped, !failureReported else { return }
        failureReported = true
        if let lastState { onUpdate?(lastState) }
        onFailure?()
    }

    private func makeItems(
        _ entries: [QueueEntry], revision: UUID, initialAutoplay: Bool? = nil
    ) async throws -> [CastQueueItem] {
        var items: [CastQueueItem] = []
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let media = try await makeMedia(entry.track)
            let data = ["entryID": entry.id.uuidString, "revision": revision.uuidString]
            items.append(
                CastQueueItem(
                    media: CastMedia(
                        contentID: media.contentID, contentType: media.contentType,
                        title: MediaTitleFormatting.song(media.title),
                        artist: MediaTitleFormatting.artist(media.artist),
                        album: MediaTitleFormatting.album(media.album), images: media.images,
                        duration: media.duration, customData: data
                    ),
                    autoplay: index == 0 ? (initialAutoplay ?? true) : true, preloadTime: 5, customData: data
                ))
        }
        return items
    }
}
