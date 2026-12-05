/// Decides when lyric interactions hide or reveal the surrounding playback controls.
public enum LyricsControlsPolicy {
    /// The direction of a deliberate scroll through the lyrics.
    public enum ScrollDirection: Sendable {
        /// Toward later lines.
        case forward
        /// Toward earlier lines.
        case back
    }

    /// The part of the lyrics that received a tap.
    public enum TapTarget: Sendable {
        /// Space outside interactive lyric content, including the header row.
        case emptySpace
        /// A lyric line that seeks to its playback position.
        case lyricLine
        /// A button that handles its own action.
        case button
    }

    /// An interaction or idle interval evaluated for control visibility.
    public enum Event: Sendable {
        /// A deliberate scroll through the lyrics.
        case scroll(ScrollDirection)
        /// Automatic or explicit following returned to the playback position.
        case followResumed
        /// A tap in the lyrics.
        case tap(TapTarget)
        /// An upward swipe that started in the bottom reveal strip.
        case bottomEdgeSwipe(upwardTravel: Double)
        /// Time since the current uninterrupted idle interval began.
        case idleElapsed(Duration)
    }

    /// Returns visibility after an event, preventing idle hiding during touch or browsing.
    public static func controlsAreHidden(
        after event: Event,
        currentlyHidden: Bool,
        touching: Bool,
        browsing: Bool,
        canHide: Bool
    ) -> Bool {
        guard canHide else { return false }
        switch event {
        // No tap brings the controls back or puts them away, so a stray touch can't pop them up; the ⌃ button
        // and a swipe up from the bottom edge show them, and they tuck away when idle.
        // Scrolling down through the lyrics puts them away to show more lines, like Apple Music; only the ⌃ brings
        // them back.
        case .scroll(.forward):
            return true
        case .scroll(.back), .followResumed, .tap:
            return currentlyHidden
        case .bottomEdgeSwipe(let upwardTravel):
            return upwardTravel >= 30 ? false : currentlyHidden
        case .idleElapsed(let elapsed):
            return currentlyHidden || (elapsed >= .seconds(3) && !touching && !browsing)
        }
    }
}
