import Foundation
import MediaPlayer

/// App actions invoked by headphone buttons, Control Center, and other system remotes.
public struct RemoteCommandHandlers: Sendable {
    /// Starts or resumes playback.
    public let play: (@MainActor @Sendable () -> Void)?
    /// Pauses playback.
    public let pause: (@MainActor @Sendable () -> Void)?
    /// Toggles between playing and paused.
    public let toggle: (@MainActor @Sendable () -> Void)?
    /// Advances to the next track.
    public let next: (@MainActor @Sendable () -> Void)?
    /// Returns to the previous track.
    public let previous: (@MainActor @Sendable () -> Void)?
    /// Seeks to a position in seconds within the current track.
    public let seek: (@MainActor @Sendable (TimeInterval) -> Void)?
    /// Loves or unloves the current track from the lock screen and Control Center.
    public let toggleLove: (@MainActor @Sendable () -> Void)?

    /// Supplies supported actions; an omitted action reports a failed command.
    public init(
        play: (@MainActor @Sendable () -> Void)? = nil,
        pause: (@MainActor @Sendable () -> Void)? = nil,
        toggle: (@MainActor @Sendable () -> Void)? = nil,
        next: (@MainActor @Sendable () -> Void)? = nil,
        previous: (@MainActor @Sendable () -> Void)? = nil,
        seek: (@MainActor @Sendable (TimeInterval) -> Void)? = nil,
        toggleLove: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.play = play
        self.pause = pause
        self.toggle = toggle
        self.next = next
        self.previous = previous
        self.seek = seek
        self.toggleLove = toggleLove
    }
}

enum RemotePlaybackCommand: Sendable {
    case play
    case pause
    case toggle
    case next
    case previous
    case seek(to: TimeInterval)
    case toggleLove
}

/// Registers system remote commands and forwards supported actions to the main actor.
@MainActor
public final class RemoteCommandBinder {
    private let center = MPRemoteCommandCenter.shared()
    private let handlers: RemoteCommandHandlers
    private var targets: [(command: MPRemoteCommand, target: Any)] = []

    /// Binds the supplied actions to the shared remote command center.
    public init(handlers: RemoteCommandHandlers) {
        self.handlers = handlers
        bind(center.playCommand, to: .play)
        bind(center.pauseCommand, to: .pause)
        bind(center.togglePlayPauseCommand, to: .toggle)
        bind(center.nextTrackCommand, to: .next)
        bind(center.previousTrackCommand, to: .previous)
        bind(center.likeCommand, to: .toggleLove)
        let target = center.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            return self?.handle(.seek(to: event.positionTime)) ?? .commandFailed
        }
        targets.append((center.changePlaybackPositionCommand, target))

        center.playCommand.isEnabled = handlers.play != nil
        center.pauseCommand.isEnabled = handlers.pause != nil
        center.togglePlayPauseCommand.isEnabled = handlers.toggle != nil
        setAvailability(canGoNext: true, canGoPrevious: true, canSeek: true)
        for command in [
            center.skipForwardCommand, center.skipBackwardCommand,
            center.seekForwardCommand, center.seekBackwardCommand,
            center.ratingCommand, center.likeCommand, center.dislikeCommand, center.bookmarkCommand,
        ] {
            command.isEnabled = false
        }
    }

    /// Shows the love button beside the transport, filled when the current track is loved; nil hides it.
    public func setLoved(_ loved: Bool?) {
        guard !targets.isEmpty else { return }
        let command = center.likeCommand
        let enabled = loved != nil && handlers.toggleLove != nil
        let changed = command.isEnabled != enabled || command.isActive != (loved == true)
        command.isEnabled = enabled
        command.isActive = loved == true
        command.localizedTitle =
            loved == true ? String(localized: "Remove from Favorites") : String(localized: "Favorite")
        command.localizedShortTitle = command.localizedTitle
        // The lock screen redraws its buttons when the song's info is published, not when a command changes, so a
        // song loved in Songbird kept an empty star there. Publishing the same info again redraws it.
        if changed {
            let info = MPNowPlayingInfoCenter.default()
            if let current = info.nowPlayingInfo { info.nowPlayingInfo = current }
        }
    }

    isolated deinit {
        unbind()
    }

    /// Updates queue and seeking availability, also requiring a corresponding action.
    public func setAvailability(canGoNext: Bool, canGoPrevious: Bool, canSeek: Bool) {
        guard !targets.isEmpty else { return }
        center.nextTrackCommand.isEnabled = canGoNext && handlers.next != nil
        center.previousTrackCommand.isEnabled = canGoPrevious && handlers.previous != nil
        center.changePlaybackPositionCommand.isEnabled = canSeek && handlers.seek != nil
    }

    /// Removes every target installed by this binder and disables its commands.
    public func unbind() {
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets.removeAll()
    }

    nonisolated func handle(_ command: RemotePlaybackCommand) -> MPRemoteCommandHandlerStatus {
        let action: (@MainActor @Sendable () -> Void)?
        switch command {
        case .play: action = handlers.play
        case .pause: action = handlers.pause
        case .toggle: action = handlers.toggle
        case .next: action = handlers.next
        case .previous: action = handlers.previous
        case .seek(let position):
            guard let seek = handlers.seek else { return .commandFailed }
            action = { seek(position) }
        case .toggleLove: action = handlers.toggleLove
        }
        guard let action else { return .commandFailed }
        Task { @MainActor in action() }
        return .success
    }

    private func bind(_ remote: MPRemoteCommand, to command: RemotePlaybackCommand) {
        let target = remote.addTarget { @Sendable [weak self] _ in
            self?.handle(command) ?? .commandFailed
        }
        targets.append((remote, target))
    }
}
