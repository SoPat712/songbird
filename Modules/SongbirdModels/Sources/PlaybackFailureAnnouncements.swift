import Foundation

/// Defers distinct playback failures until speech is allowed, delivering one at a time.
public struct PlaybackFailureAnnouncements: Sendable {
    private var receivedIDs: Set<UUID> = []
    private var pending: [String] = []
    private var activeMessage: String?

    /// Creates an empty announcement queue.
    public init() {}

    /// Whether failure speech is in progress, so lyric speech can wait for it to finish.
    public var isAnnouncing: Bool { activeMessage != nil }

    /// Retains a failure once by identity, including when another failure has the same message.
    public mutating func receive(id: UUID, message: String) {
        guard receivedIDs.insert(id).inserted else { return }
        pending.append(message)
    }

    /// Starts the next failure only when speech is allowed and the previous announcement has finished.
    public mutating func nextAnnouncement(isAllowed: Bool) -> String? {
        guard isAllowed, activeMessage == nil, !pending.isEmpty else { return nil }
        let message = pending.removeFirst()
        activeMessage = message
        return message
    }

    /// Finishes the active failure without responding to unrelated announcement completions.
    public mutating func announcementFinished(_ message: String) {
        guard activeMessage == message else { return }
        activeMessage = nil
    }
}
