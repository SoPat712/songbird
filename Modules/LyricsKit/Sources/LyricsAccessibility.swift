/// Keeps lyric browsing and spoken updates paused until the listener explicitly follows playback.
public struct LyricsFollowingState: Sendable {
    /// Whether playback must leave the listener's scroll position alone.
    public private(set) var isBrowsing = false
    private var announcementsArePaused = false
    private var lastAnnouncedLine: Int?

    /// Starts by following playback.
    public init() {}

    /// Pauses scrolling and announcements when the listener scrolls or moves accessibility focus.
    public mutating func beginBrowsing() {
        isBrowsing = true
        announcementsArePaused = true
    }

    /// Restores scrolling after a touch interaction, unless an accessibility service is active.
    /// Spoken updates remain paused until an explicit follow action.
    @discardableResult
    public mutating func resumeAutomatically(accessibilityInteractionIsActive: Bool) -> Bool {
        guard isBrowsing, !accessibilityInteractionIsActive else { return false }
        isBrowsing = false
        return true
    }

    /// Restores both scrolling and spoken updates through the follow button.
    public mutating func followPlayback() {
        isBrowsing = false
        announcementsArePaused = false
    }

    /// Clears line identity when the lyrics change, preserving any ongoing browsing.
    public mutating func resetAnnouncements() {
        lastAnnouncedLine = nil
    }

    /// Consumes a distinct current line only when spoken updates are allowed.
    public mutating func shouldAnnounce(_ index: Int?, voiceOverIsRunning: Bool, isVisible: Bool) -> Bool {
        guard voiceOverIsRunning, isVisible, !isBrowsing, !announcementsArePaused,
            let index, index != lastAnnouncedLine
        else { return false }
        lastAnnouncedLine = index
        return true
    }
}

/// Contrast limits shared by lyric rows and their word renderer.
public struct LyricsContrastStyle: Sendable {
    /// Whether Increase Contrast is enabled.
    public let isIncreased: Bool

    /// Creates styling limits for the current contrast setting.
    public init(isIncreased: Bool) {
        self.isIncreased = isIncreased
    }

    /// Whether distant lines may use the normal blur treatment.
    public var allowsBlur: Bool { !isIncreased }

    /// Preserves normal styling or gives inactive text at least sixty percent opacity.
    public func lineOpacity(_ normalOpacity: Double) -> Double {
        isIncreased ? max(0.6, normalOpacity) : normalOpacity
    }

    /// Compensates for background-vocal dimming so unsung words retain fifty-five percent opacity.
    public func unsungWordOpacity(fullOpacity: Double) -> Double {
        isIncreased ? min(1, 0.55 / max(0.6, fullOpacity)) : 0.32
    }
}
