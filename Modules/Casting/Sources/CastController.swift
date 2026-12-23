import CastKit
import Foundation
import Observation
import Player
import ServerKit

/// Cast discovery and authenticated sessions for the shared Play on picker.
@MainActor
@Observable
public final class CastController {
    /// A Chromecast or speaker group found on the local network.
    public struct Device: Identifiable, Hashable, Sendable {
        /// The stable Bonjour identity, independent of a group's leader.
        public let id: String
        /// The listener's device name.
        public let name: String
        /// The receiver model, when advertised.
        public let model: String?
        /// Whether the endpoint represents a speaker group.
        public let isGroup: Bool

        /// Creates a device description without retaining network objects.
        public init(id: String, name: String, model: String?, isGroup: Bool = false) {
            self.id = id
            self.name = name
            self.model = model
            self.isGroup = isGroup
        }
    }

    /// Cast devices currently visible on the network.
    public private(set) var devices: [Device] = []
    /// The device Songbird is casting to, if any.
    public private(set) var connectedDevice: Device?
    /// The receiver whose session is starting.
    public private(set) var connectingDevice: Device?
    /// The connected speaker's own volume from zero to one, or nil while disconnected.
    public private(set) var volume: Float?
    /// The most recent failure, retained until the alert is dismissed.
    public private(set) var failure: Failure?
    /// Whether a Play on sheet is currently presenting discovery and session controls.
    public private(set) var isPickerPresented = false
    /// Whether iOS keeps Songbird from looking for devices: Local Network access is turned off for it.
    public private(set) var isLocalNetworkDenied = false

    /// A connection or receiver failure presented by the app.
    public struct Failure: Identifiable, Sendable {
        /// Distinguishes consecutive failures on the same device.
        public let id = UUID()
        /// The alert title.
        public let title: String
        /// The authentication or server reachability explanation.
        public let message: String
    }

    @ObservationIgnored private weak var player: PlayerController?
    @ObservationIgnored private weak var accounts: AccountManager?
    @ObservationIgnored private let discovery: any CastDiscovering
    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    @ObservationIgnored private var discoveryUpdateTask: Task<Void, Never>?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var receiverTask: Task<Void, Never>?
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored private var cacheTask: Task<CastFileCRLCache, Never>?
    /// Sends the slider's levels one at a time, the newest next.
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var wantedVolume: Float?
    @ObservationIgnored private var session: CastSession?
    @ObservationIgnored private var remote: CastRemotePlayback?
    @ObservationIgnored private var resolvedDevices: [CastDevice] = []
    @ObservationIgnored private var selectedReceiver: CastDevice?
    @ObservationIgnored private var pickerCount = 0
    @ObservationIgnored private var discoveryRunning = false
    @ObservationIgnored private var chosenAccountID: UUID?
    @ObservationIgnored private var endingDeviceID: String?
    @ObservationIgnored private var pendingDevice: Device?
    /// Whether the music was playing when it left one speaker for another: it goes on once the other one has it.
    @ObservationIgnored private var resumesOnNextDevice = false
    @ObservationIgnored private var applicationActive = true
    @ObservationIgnored private var connectionDropped = false
    @ObservationIgnored private var reconnecting = false
    @ObservationIgnored private var resumeDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var generation = UUID()

    /// Creates an idle session owner; configure its player before connecting.
    public init() { discovery = CastDiscovery() }

    init(discovery: any CastDiscovering) { self.discovery = discovery }

    deinit {
        discoveryTask?.cancel()
        discoveryUpdateTask?.cancel()
        connectTask?.cancel()
        receiverTask?.cancel()
        stateTask?.cancel()
        let discovery = discovery
        let session = session
        Task {
            await discovery.stop()
            await session?.disconnect()
        }
    }

    /// Connects Cast playback to the app's existing player and authenticated account.
    public func configure(player: PlayerController, accounts: AccountManager) {
        self.player = player
        self.accounts = accounts
        observeAccount()
    }

    /// Keeps discovery active while a Play on sheet is visible.
    public func beginDiscovery() {
        pickerCount += 1
        isPickerPresented = true
        updateDiscovery()
    }

    /// Stops discovery after the last sheet closes unless a session remains active.
    public func endDiscovery() {
        pickerCount = max(0, pickerCount - 1)
        isPickerPresented = pickerCount > 0
        updateDiscovery()
    }

    /// Connects to a device and moves playback to it.
    public func connect(to device: Device) {
        guard connectedDevice?.id != device.id, connectingDevice == nil,
            let player, let connection = accounts?.currentMusicConnection
        else { return }
        if session != nil || endingDeviceID != nil {
            pendingDevice = device
            // Handed back playing, the music came out of the iPhone until the other speaker was ready.
            if remote != nil, endingDeviceID == nil, player.isPlaying {
                resumesOnNextDevice = true
                player.pause()
            }
            endSession()
            return
        }
        guard let receiver = resolvedDevices.first(where: { $0.id == device.id }) else {
            publishFailure(for: device, reason: .speakerUnreachable)
            return
        }
        failure = nil
        chosenAccountID = player.accountId
        selectedReceiver = receiver
        connectingDevice = device
        let token = UUID()
        generation = token
        updateDiscovery()
        connectTask = Task { [weak self] in
            guard let self else { return }
            let session = await self.makeSession(device: receiver)
            guard !Task.isCancelled, self.generation == token else {
                await session.disconnect()
                return
            }
            self.session = session
            do {
                try await session.connect()
                guard !Task.isCancelled, self.generation == token,
                    self.player?.accountId == self.chosenAccountID,
                    self.accounts?.currentAccountId == self.chosenAccountID
                else {
                    await session.disconnect()
                    return
                }
                let target = CastRemotePlayback(session: session, deviceName: device.name, musicConnection: connection)
                target.onStop = { [weak self, weak target] in
                    guard let self, let target, self.remote === target else { return }
                    self.finishSession()
                }
                target.onFailure = { [weak self, weak target] in
                    guard let self, let target, self.remote === target else { return }
                    Task { [weak self, weak target] in
                        guard let current = self?.session else { return }
                        let state = await current.state
                        guard let self, let target, self.remote === target else { return }
                        guard self.session === current else { return }
                        if state == .ended {
                            self.sessionEnded()
                        } else if case .failed = state {
                            self.connectionDropped = true
                            target.suspendConnection()
                            if self.applicationActive { self.reconnect() }
                        } else if !self.connectionDropped {
                            self.publishFailure(for: device)
                            self.disconnect()
                        }
                    }
                }
                target.onWaitingCommand = { [weak self, weak target] in
                    guard let self, let target, self.remote === target else { return }
                    self.rejoinForCommand()
                }
                self.remote = target
                self.connectingDevice = nil
                self.connectedDevice = device
                self.observeSession(session)
                self.player?.setRemoteTarget(target)
                if self.resumesOnNextDevice {
                    self.resumesOnNextDevice = false
                    self.player?.resume()
                }
                self.updateDiscovery()
            } catch {
                guard self.generation == token, !Task.isCancelled else { return }
                self.publishFailure(
                    for: device,
                    reason: error as? CastError == .authenticationFailed ? .authentication : .speakerUnreachable)
                self.finishSession()
            }
        }
    }

    /// Ends the Cast session and resumes playback on this device.
    public func disconnect() {
        pendingDevice = nil
        endSession()
        // This device was chosen while the music was on its way to another speaker.
        if resumesOnNextDevice {
            resumesOnNextDevice = false
            player?.resume()
        }
    }

    private func endSession() {
        guard endingDeviceID == nil else { return }
        connectTask?.cancel()
        if let target = remote {
            endingDeviceID = connectedDevice?.id
            target.captureState()
            target.onDisconnect?()
            target.stop()
            updateDiscovery()
        } else {
            finishSession()
        }
    }

    /// Sets device or group volume, independently of the stream level used by sleep fades.
    public func setVolume(_ volume: Float) {
        guard remote != nil, !connectionDropped, let session else { return }
        let level = CastStreamVolume.clamped(volume)
        self.volume = level
        wantedVolume = level
        guard volumeTask == nil else { return }
        // Each answer carries the level it set. Those of a drag's earlier steps pulled the slider back under the finger.
        volumeTask = Task { [weak self] in
            while let next = self?.wantedVolume {
                self?.wantedVolume = nil
                try? await session.setVolume(Double(next))
            }
            let reported = await session.receiverStatus?.volume?.level
            guard let self else { return }
            self.volumeTask = nil
            // The speaker's own word at the end: some have a fixed level.
            if self.session === session, let reported { self.volume = CastStreamVolume.clamped(Float(reported)) }
        }
    }

    /// Clears the failure after its alert is dismissed.
    public func dismissFailure() { failure = nil }

    /// Rejoins a suspended connection once when the app becomes active.
    public func setApplicationActive(_ active: Bool) {
        let returningToForeground = active && !applicationActive
        applicationActive = active
        guard active, let session, remote != nil, !reconnecting, endingDeviceID == nil else { return }
        if returningToForeground { resumeDeadline = .now.advanced(by: .seconds(10)) }
        Task { [weak self] in
            let state = await session.state
            guard let self, self.applicationActive, self.session === session else { return }
            switch state {
            case .failed, .disconnected:
                self.connectionDropped = true
                self.remote?.suspendConnection()
                self.reconnect()
            case .connected:
                // A write probes sockets that survived suspension without an EOF notification.
                do {
                    _ = try await session.refreshReceiverStatus()
                    if self.session === session { self.resumeDeadline = nil }
                } catch {
                    guard self.session === session else { return }
                    self.connectionDropped = true
                    self.remote?.suspendConnection()
                    self.reconnect()
                }
            case .ended: self.sessionEnded()
            case .connecting: break
            }
        }
    }

    private func updateDiscovery() {
        let shouldRun = CastDiscoveryPolicy.shouldDiscover(
            pickerCount: pickerCount,
            hasSession: connectingDevice != nil || connectedDevice != nil || endingDeviceID != nil
        )
        guard shouldRun != discoveryRunning else { return }
        discoveryRunning = shouldRun
        let previous = discoveryUpdateTask
        let discovery = discovery
        if shouldRun, discoveryTask == nil {
            discoveryTask = Task { [weak self] in
                await discovery.observeAccess { [weak self] allowed in await self?.localNetworkChanged(allowed) }
                for await receivers in await discovery.devices() {
                    guard !Task.isCancelled, let self else { return }
                    self.resolvedDevices = receivers
                    self.devices = receivers.map(Self.description)
                }
            }
        }
        discoveryUpdateTask = Task { [weak self] in
            await previous?.value
            if shouldRun {
                guard self?.discoveryRunning == true else { return }
                await discovery.start()
            } else {
                await discovery.stop()
            }
        }
    }

    private func localNetworkChanged(_ allowed: Bool) {
        if isLocalNetworkDenied == allowed { isLocalNetworkDenied = !allowed }
    }

    /// Looks again after the app was away: Local Network access may have been turned on in Settings meanwhile.
    public func lookAgain() {
        guard isLocalNetworkDenied, discoveryRunning else { return }
        let discovery = discovery
        Task { await discovery.refresh() }
    }

    private func makeSession(device: CastDevice, senderID: String? = nil) async -> CastSession {
        if cacheTask == nil {
            cacheTask = Task.detached {
                let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                return CastFileCRLCache(fileURL: support.appendingPathComponent("Songbird/Cast/revocations.json"))
            }
        }
        let cache = await cacheTask!.value
        return CastSession(
            device: device, authenticator: CastDeviceVerifier(crlCache: cache),
            senderID: senderID ?? "sender-\(UUID().uuidString.lowercased())", userAgent: "Songbird/1.0"
        )
    }

    private func observeSession(_ session: CastSession) {
        receiverTask?.cancel()
        stateTask?.cancel()
        receiverTask = Task { [weak self] in
            for await status in await session.receiverStatuses() {
                guard !Task.isCancelled, let self, self.session === session else { return }
                guard self.volumeTask == nil else { continue }
                self.volume = status.volume?.level.map { CastStreamVolume.clamped(Float($0)) }
            }
        }
        stateTask = Task { [weak self] in
            for await state in await session.states() {
                guard !Task.isCancelled, let self, self.session === session, self.endingDeviceID == nil else { return }
                switch state {
                case .ended: self.sessionEnded()
                case .failed, .disconnected:
                    self.connectionDropped = true
                    self.remote?.suspendConnection()
                    if self.applicationActive { self.reconnect() }
                case .connected, .connecting: break
                }
            }
        }
    }

    /// A command from the lock screen or the Watch reaches the app in the background, where it doesn't rejoin by itself:
    /// a pause was only carried out once the app was opened again.
    private func rejoinForCommand() {
        guard connectionDropped, !reconnecting, endingDeviceID == nil else { return }
        resumeDeadline = .now.advanced(by: .seconds(10))
        reconnect()
    }

    private func reconnect() {
        guard !reconnecting, connectionDropped, let old = session,
            let receiver = selectedReceiver, let device = connectedDevice
        else { return }
        reconnecting = true
        stateTask?.cancel()
        receiverTask?.cancel()
        let token = generation
        let deadline = resumeDeadline ?? .now.advanced(by: .seconds(10))
        connectTask = Task { [weak self] in
            guard let self else { return }
            await old.disconnect()
            self.resolvedDevices = []
            await self.discovery.refresh()
            // Give Bonjour a chance to resolve a group's current leader first.
            for _ in 0..<10 {
                if self.resolvedDevices.contains(where: { $0.id == device.id }) { break }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            while true {
                let endpoint = self.resolvedDevices.first { $0.id == device.id } ?? receiver
                let replacement = await self.makeSession(device: endpoint, senderID: old.senderID)
                guard !Task.isCancelled, self.generation == token else {
                    await replacement.disconnect()
                    return
                }
                self.session = replacement
                do {
                    try await self.rejoin(replacement, at: endpoint, before: deadline, token: token)
                    return
                } catch {
                    guard self.generation == token, !Task.isCancelled else { return }
                    // Wi-Fi that is still coming back refuses at once, so the speaker is asked until the time is up.
                    if Self.canTryAgain(after: error), .now.advanced(by: .seconds(1)) < deadline {
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                        guard self.generation == token else { return }
                        continue
                    }
                    // Asked by a command from the lock screen, away from home or with the network asleep: the speaker
                    // plays on, so opening the app, or another command, looks for it again.
                    if !self.applicationActive, Self.canTryAgain(after: error) || error as? CastError == .timedOut {
                        self.reconnecting = false
                        self.resumeDeadline = nil
                        return
                    }
                    if error as? CastError == .authenticationFailed {
                        self.publishFailure(for: device, reason: .authentication)
                    }
                    // Transport loss and takeover return to the local timeline without an alert.
                    self.sessionEnded()
                    return
                }
            }
        }
    }

    /// Joins what the speaker plays; ends the session when that isn't Songbird's any more.
    private func rejoin(
        _ replacement: CastSession, at endpoint: CastDevice, before deadline: ContinuousClock.Instant, token: UUID
    ) async throws {
        try await Self.connectForResume(replacement, deadline: deadline)
        guard !Task.isCancelled, generation == token else {
            await replacement.disconnect()
            return
        }
        let status = await replacement.mediaStatus
        guard let status, remote?.canResume(status) == true else {
            sessionEnded()
            return
        }
        if status.playerState != .idle {
            try await replacement.adoptMediaSession(status.mediaSessionID)
        }
        selectedReceiver = endpoint
        connectionDropped = false
        reconnecting = false
        resumeDeadline = nil
        remote?.replaceSession(replacement)
        observeSession(replacement)
    }

    private static func canTryAgain(after error: any Error) -> Bool {
        switch error as? CastError {
        case .connectionFailed, .connectionClosed, .deviceLost: true
        default: false
        }
    }

    private static func connectForResume(_ session: CastSession, deadline: ContinuousClock.Instant) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await session.connect(launchIfNeeded: false) }
            group.addTask {
                try await ContinuousClock().sleep(until: deadline)
                await session.disconnect()
                throw CastError.timedOut
            }
            defer { group.cancelAll() }
            do { try await group.next() } catch {
                await session.disconnect()
                throw error
            }
        }
    }

    private func sessionEnded() {
        let target = remote
        remote = nil
        target?.sessionEnded()
        finishSession()
    }

    private func finishSession() {
        generation = UUID()
        let token = generation
        connectTask?.cancel()
        receiverTask?.cancel()
        stateTask?.cancel()
        let session = session
        self.session = nil
        remote?.detach()
        remote = nil
        connectingDevice = nil
        connectedDevice = nil
        volume = nil
        selectedReceiver = nil
        chosenAccountID = nil
        reconnecting = false
        resumeDeadline = nil
        connectionDropped = false
        endingDeviceID = endingDeviceID ?? session.map { _ in "ending" }
        updateDiscovery()
        Task { [weak self] in
            await session?.disconnect()
            guard let self, self.generation == token else { return }
            self.endingDeviceID = nil
            self.updateDiscovery()
            if let pending = self.pendingDevice {
                self.pendingDevice = nil
                self.connect(to: pending)
                if self.connectingDevice == nil { self.resumesOnNextDevice = false }
            }
        }
    }

    private enum FailureReason {
        /// The speaker couldn't load from the music server.
        case serverUnreachable
        /// This device couldn't connect to the speaker.
        case speakerUnreachable
        /// The speaker failed the Cast device check.
        case authentication
    }

    private func publishFailure(for device: Device, reason: FailureReason = .serverUnreachable) {
        resumesOnNextDevice = false
        let certificates = chosenAccountID.flatMap { accounts?.trustedCertificates(for: $0) }
        let headers = chosenAccountID.flatMap { accounts?.customHeaders(for: $0) }
        let message =
            switch reason {
            case .serverUnreachable:
                Self.serverMessage(
                    deviceName: device.name, hasTrustedCertificate: certificates?.isEmpty == false,
                    hasHeaders: headers?.isEmpty == false)
            case .speakerUnreachable:
                String(
                    localized:
                        "Couldn't connect to \(device.name). Make sure it's on and on the same Wi-Fi as this device.")
            case .authentication:
                String(localized: "\(device.name) couldn't prove it's a genuine Google Cast device.")
            }
        failure = Failure(title: String(localized: "Couldn't play on \(device.name)"), message: message)
    }

    /// A speaker loads the music itself. It can't be told to trust a certificate of the server's own, and it sends
    /// none of the headers this app adds, so with either the usual advice would lead nowhere.
    static func serverMessage(deviceName: String, hasTrustedCertificate: Bool, hasHeaders: Bool) -> String {
        if hasTrustedCertificate {
            return String(
                localized:
                    "\(deviceName) couldn't load from your server. Cast devices don't accept the certificate you trusted for it. Use an address with a public certificate."
            )
        }
        if hasHeaders {
            return String(
                localized:
                    "\(deviceName) couldn't load from your server. Cast devices can't send the custom headers you added for it. Use an address that works without them."
            )
        }
        return String(
            localized:
                "\(deviceName) couldn't reach your server. Cast works on your home network or with a public HTTPS server address."
        )
    }

    private func observeAccount() {
        let accountID = withObservationTracking {
            accounts?.currentAccountId
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeAccount() }
        }
        if session != nil || connectingDevice != nil, accountID != chosenAccountID {
            pendingDevice = nil
            resumesOnNextDevice = false
            endSession()
        }
    }

    private static func description(_ device: CastDevice) -> Device {
        Device(
            id: device.id, name: device.name, model: device.model.isEmpty ? nil : device.model, isGroup: device.isGroup)
    }
}
