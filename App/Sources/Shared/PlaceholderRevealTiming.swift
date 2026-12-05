import Foundation

/// Where a screen stands between its loading placeholder and its content.
enum PlaceholderRevealStage: Equatable, Sendable {
    /// The placeholder shows; content waits hidden.
    case waiting
    /// Content rows rise into their slots top to bottom as the placeholder rows there fade.
    case revealing
    /// Only content remains, so later refreshes don't replay the reveal.
    case settled
}

/// How content takes over a placeholder row by row, rising in like lyrics do.
struct PlaceholderRevealTiming: Equatable, Sendable {
    var rowDuration: TimeInterval = 0.35
    var stagger: TimeInterval = 0.03
    /// Rows past this slot start with it, so a long list doesn't keep arriving.
    var lastStaggeredSlot = 11
    var rise: CGFloat = 10
    /// Reduce Motion's plain crossfade.
    var fadeDuration: TimeInterval = 0.25
    /// A placeholder gone sooner than this was only waiting on the on-device cache, so its
    /// content appears as it always has.
    var minimumPlaceholderTime: TimeInterval = 0.12

    static let standard = PlaceholderRevealTiming()

    func delay(slot: Int, reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0 : Double(min(max(0, slot), lastStaggeredSlot)) * stagger
    }

    func duration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? fadeDuration : rowDuration
    }

    func rise(reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 0 : rise
    }

    /// From the swap until the last row has come to rest, when the faded placeholder can go.
    func settleDelay(reduceMotion: Bool) -> TimeInterval {
        delay(slot: lastStaggeredSlot, reduceMotion: reduceMotion) + duration(reduceMotion: reduceMotion) + 0.1
    }

    /// The stage after the placeholder comes or goes, given how long it has been showing.
    func stage(
        after stage: PlaceholderRevealStage, isPlaceholder: Bool, shownFor elapsed: TimeInterval
    ) -> PlaceholderRevealStage {
        if isPlaceholder { return .waiting }
        guard stage == .waiting else { return stage }
        return elapsed >= minimumPlaceholderTime ? .revealing : .settled
    }

    /// Slots for a list's rows in order. Only the first few can be on screen as the list arrives, so
    /// `ids` may stop there; every other row starts with the last staggered slot.
    func slots<ID: Hashable>(for ids: some Sequence<ID>) -> PlaceholderRevealSlots<ID> {
        var slots: [ID: Int] = [:]
        for (slot, id) in zip(0...lastStaggeredSlot, ids) where slots[id] == nil {
            slots[id] = slot
        }
        return PlaceholderRevealSlots(slots: slots, last: lastStaggeredSlot)
    }
}

struct PlaceholderRevealSlots<ID: Hashable> {
    fileprivate let slots: [ID: Int]
    fileprivate let last: Int

    subscript(id: ID) -> Int { slots[id] ?? last }
}
