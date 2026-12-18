import Foundation

/// System changes that require the app to pause, resume, or rebuild playback.
public enum AudioSessionEvent: Sendable, Equatable {
    /// Another audio session interrupted playback.
    case interruptionBegan
    /// The interruption ended, with the system's recommendation about resuming.
    case interruptionEnded(shouldResume: Bool)
    /// The current output device disconnected.
    case outputLost
    /// Media services restarted and the audio engine must be rebuilt.
    case mediaServicesReset
    /// The app returned to the foreground and can retry preparing its audio system.
    case applicationBecameActive
}

#if os(iOS)
import AVFAudio
import os
import UIKit

/// Configures background music playback and forwards audio-session changes.
@MainActor
public final class AudioSessionController {
    /// Receives system events on the main actor while the controller is configured.
    public var onEvent: (@MainActor (AudioSessionEvent) -> Void)?
    /// Receives the route's output latency after activation and route changes.
    public var onOutputLatencyChange: (@MainActor (TimeInterval) -> Void)?

    private let worker = AudioSessionWorker()
    private var observers: [any NSObjectProtocol] = []

    /// Creates an inactive controller without installing notification observers.
    public init() {}

    isolated deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Configures long-form playback off the main actor and begins observing system changes.
    public func configure() async {
        if observers.isEmpty { observeNotifications() }
        try? await worker.configure()
        onOutputLatencyChange?(await worker.outputLatency())
    }

    private func observeNotifications() {
        for name in [
            AVAudioSession.interruptionNotification,
            AVAudioSession.routeChangeNotification,
            AVAudioSession.mediaServicesWereResetNotification,
        ] {
            let observer = NotificationCenter.default.addObserver(
                forName: name,
                object: AVAudioSession.sharedInstance(),
                queue: nil
            ) { @Sendable [weak self] notification in
                let event = Self.event(from: notification)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let event {
                        self.onEvent?(event)
                        await self.worker.receive(event)
                    }
                    self.onOutputLatencyChange?(await self.worker.outputLatency())
                }
            }
            observers.append(observer)
        }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in self?.onEvent?(.applicationBecameActive) }
            })
    }

    /// Activates the session before playback, allowing transient failures to be retried.
    public func activate() async throws {
        await configure()
        do { try await worker.activate() } catch { throw AudioSystemError(error) }
        onOutputLatencyChange?(await worker.outputLatency())
    }

    /// Deactivates after playback stops and allows other apps to resume their audio.
    public func deactivate() async {
        await worker.deactivate()
    }

    private nonisolated static func event(from notification: Notification) -> AudioSessionEvent? {
        switch notification.name {
        case AVAudioSession.interruptionNotification:
            guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                let type = AVAudioSession.InterruptionType(rawValue: rawType)
            else { return nil }
            switch type {
            case .began:
                return .interruptionBegan
            case .ended:
                let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                return .interruptionEnded(shouldResume: options.contains(.shouldResume))
            @unknown default:
                return nil
            }
        case AVAudioSession.routeChangeNotification:
            guard let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            else { return nil }
            return .outputLost
        case AVAudioSession.mediaServicesWereResetNotification:
            return .mediaServicesReset
        default:
            return nil
        }
    }
}

// Session configuration and activation can block, so they run on this actor.
private actor AudioSessionWorker {
    private let session = AVAudioSession.sharedInstance()
    private let logger = Logger(subsystem: "me.joshpatra.songbird", category: "audio-session")
    private var isConfigured = false
    private var isActive = false

    func configure() throws {
        if isConfigured { return }
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            isConfigured = true
        } catch {
            logger.error("Could not configure audio session: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func activate() throws {
        try configure()
        do {
            try session.setActive(true)
            isActive = true
        } catch {
            logger.error("Could not activate audio session: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func deactivate() {
        guard isActive else { return }
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            isActive = false
        } catch {
            logger.error("Could not deactivate audio session: \(error.localizedDescription, privacy: .public)")
        }
    }

    // A render timestamp already marks when its buffer starts playing, so only the route's own delay is
    // added; adding the I/O buffer duration as well counted one buffer twice and drew lyrics late.
    func outputLatency() -> TimeInterval {
        session.outputLatency
    }

    func receive(_ event: AudioSessionEvent) {
        switch event {
        case .interruptionBegan, .interruptionEnded:
            isActive = false
        case .mediaServicesReset:
            isActive = false
            isConfigured = false
        case .outputLost, .applicationBecameActive:
            break
        }
    }
}
#endif
