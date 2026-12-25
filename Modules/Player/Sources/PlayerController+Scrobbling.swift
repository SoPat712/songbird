import Foundation
import ObjectiveC
import Observation
import PlaybackEngine
import ServerKit
import SongbirdModels

extension PlayerController {
    /// Observes playback for connected services on non-allstarr accounts.
    /// Call once after creating the controller; repeated calls are harmless.
    public func observeScrobbling(accounts: AccountManager) {
        #if DEBUG
        if UnreportedPlays.isOn { return }
        #endif
        guard objc_getAssociatedObject(self, &PlayerScrobblingAssociation.key) == nil else { return }
        let observer = PlayerScrobblingObserver(player: self, accounts: accounts)
        objc_setAssociatedObject(self, &PlayerScrobblingAssociation.key, observer, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        observer.start()
    }
}

@MainActor
private enum PlayerScrobblingAssociation {
    static var key: UInt8 = 0
}

@MainActor
private final class PlayerScrobblingObserver {
    private weak var player: PlayerController?
    private weak var accounts: AccountManager?
    private let manager = ScrobblingManager.shared
    private var configurationTask: Task<Void, Never>?
    private var sampleTask: Task<Void, Never>?
    private var submissionTasks: [UUID: Task<Void, Never>] = [:]
    private var nowPlayingTask: Task<Void, Never>?
    private var loadedAccounts: Set<UUID> = []
    private var configurationID = UUID()
    private var accountID: UUID?
    private var services: Set<ScrobblingService> = []
    private var listening = PlayerScrobbleListeningState()
    private var nowPlayingServices: Set<ScrobblingService> = []
    private var nowPlayingAttempt: ContinuousClock.Instant?
    private var nowPlayingRequestID = UUID()

    init(player: PlayerController, accounts: AccountManager) {
        self.player = player
        self.accounts = accounts
    }

    isolated deinit {
        configurationTask?.cancel()
        sampleTask?.cancel()
        for task in submissionTasks.values { task.cancel() }
        nowPlayingTask?.cancel()
    }

    func start() {
        observeConfiguration()
        observePlayback()
    }

    private func observeConfiguration() {
        guard let accounts else { return }
        let snapshot = withObservationTracking {
            (
                accounts.currentAccountId,
                accounts.currentCapabilities != nil || accounts.currentAccount?.isAllstarr == true,
                accounts.isLoaded,
                manager.connections
            )
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeConfiguration() }
        }
        configurationID = UUID()
        let requestID = configurationID
        configurationTask?.cancel()
        configurationTask = Task { [weak self] in
            guard let self else { return }
            let id = snapshot.0
            if let id, !self.loadedAccounts.contains(id) {
                do {
                    try await self.manager.load(accountID: id)
                    self.loadedAccounts.insert(id)
                } catch {
                    guard self.configurationID == requestID, !Task.isCancelled else { return }
                    self.configure(accountID: nil, services: [])
                    await self.manager.delivery.activate(accountID: nil)
                    return
                }
            }
            guard self.configurationID == requestID, !Task.isCancelled else { return }
            let enabledID = snapshot.2 && !snapshot.1 ? id : nil
            let services = enabledID.flatMap { self.manager.connections[$0] }.map { Set($0.keys) } ?? []
            self.configure(accountID: services.isEmpty ? nil : enabledID, services: services)
            await self.manager.delivery.activate(accountID: self.accountID)
            guard self.configurationID == requestID, !Task.isCancelled else { return }
            self.sample()
        }
    }

    private func configure(accountID: UUID?, services: Set<ScrobblingService>) {
        guard self.accountID != accountID || self.services != services else { return }
        self.accountID = accountID
        self.services = services
        listening = PlayerScrobbleListeningState()
        resetNowPlaying()
    }

    private func observePlayback() {
        guard let player else { return }
        _ = withObservationTracking {
            (
                player.queue.current?.id, player.playbackID, player.currentTrack, player.status, player.isPlaying,
                player.position, player.duration
            )
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observePlayback() }
        }
        sample()
    }

    private func sample() {
        sampleTask?.cancel()
        sampleTask = nil
        guard let accountID, !services.isEmpty, let player, let track = player.currentTrack,
            let currentEntryID = player.queue.current?.id,
            accounts?.currentAccountId == accountID,
            accounts?.currentCapabilities == nil,
            accounts?.currentAccount?.isAllstarr != true
        else { return }
        let instant = ContinuousClock.now
        let position = player.position.isFinite ? max(0, player.position) : 0
        let isPlaying = player.status == .playing && player.isPlaying
        let changed = listening.sample(
            track: track, entryId: currentEntryID, playbackId: player.playbackID,
            position: position, isPlaying: isPlaying, instant: instant,
            duration: player.duration ?? track.duration,
            crossfadeSeconds: player.playbackSettings.crossfadeSeconds,
            crossfadeInsideAlbums: player.playbackSettings.crossfadeInsideAlbums
        )
        if changed {
            resetNowPlaying()
        }
        let delivery = manager.delivery
        let services = services
        if !isPlaying { resetNowPlaying() }
        let duration = player.duration ?? track.duration
        let pending = listening.retiredListens + [listening.pendingListen(duration: duration)].compactMap { $0 }
        for listen in pending where submissionTasks[listen.id] == nil {
            submissionTasks[listen.id] = Task { [weak self] in
                // Persist before delivery; a network failure leaves the listen queued.
                do {
                    try await delivery.enqueue(listen, accountID: accountID, services: services)
                    guard let self else { return }
                    self.listening.didSubmit(listen.id)
                    self.submissionTasks[listen.id] = nil
                } catch {
                    self?.submissionTasks[listen.id] = nil
                }
            }
        }
        guard let listen = listening.listen else { return }
        let nowPlaying = isPlaying ? services.subtracting(nowPlayingServices) : []
        let canRetryNowPlaying = nowPlayingAttempt.map { seconds($0.duration(to: instant)) >= 30 } ?? true
        if !nowPlaying.isEmpty, nowPlayingTask == nil, canRetryNowPlaying {
            nowPlayingAttempt = instant
            let requestID = nowPlayingRequestID
            nowPlayingTask = Task { [weak self] in
                let delivered = await delivery.nowPlaying(listen, accountID: accountID, services: nowPlaying)
                guard let self, self.nowPlayingRequestID == requestID, !Task.isCancelled else { return }
                self.nowPlayingServices.formUnion(delivered)
                self.nowPlayingTask = nil
            }
        }
        if isPlaying {
            sampleTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.sample()
            }
        }
    }

    private func resetNowPlaying() {
        nowPlayingTask?.cancel()
        nowPlayingTask = nil
        nowPlayingRequestID = UUID()
        nowPlayingAttempt = nil
        nowPlayingServices = []
    }

    private func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
    }
}
