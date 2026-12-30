import Foundation
import PlaybackEngine

/// Where a row held over another goes: it changes places with it once it covers more than half of it.
///
/// UIKit has the two change places as soon as the finger is over the other row. The next-song card is taller than a
/// song: after the swap the finger was over the card again, and song and card went back and forth with every
/// movement, with a tick each time, for as long as the song was held there.
enum QueueReorderPlace {
    /// `frame` is the row's at `proposed`, as things lie now; `height` is that of the held row, whose middle is `y`.
    static func target(proposed: Int, current: Int, y: CGFloat, over frame: CGRect, height: CGFloat) -> Int {
        if proposed < current { return y < frame.midY + height / 2 ? proposed : proposed + 1 }
        if proposed > current { return y > frame.midY - height / 2 ? proposed : proposed - 1 }
        return current
    }
}

/// One native reorder range, with fixed headers marking the queue's section boundaries.
struct QueueListOrder {
    enum ID: Hashable, Sendable {
        case historyHeader
        case header(PlayQueue.Section)
        case nextCard
        /// The "Up next" label with Shuffle, Repeat and Autoplay, above the next-song card.
        case afterThat
        case autoplayLoading
        case entry(UUID)
        /// History rows have their own identity, so a song can stay in a not-yet-updated History while it is
        /// already back in Playing Next.
        case historyEntry(UUID)
    }

    struct Item: Identifiable, Equatable, Sendable {
        let section: PlayQueue.Section?
        let entry: QueueEntry?
        let index: Int
        var presentationID: ID? = nil

        var id: ID {
            if let presentationID { return presentationID }
            if let entry { return section == nil ? .historyEntry(entry.id) : .entry(entry.id) }
            return section.map(ID.header) ?? .historyHeader
        }
    }

    struct Move: Equatable, Sendable {
        let entryID: UUID
        let section: PlayQueue.Section
        let index: Int
    }

    let items: [Item]
    private let isAutoplayOn: Bool

    init(queue: PlayQueue, autoplayRows: [QueueEntry], showsAutoplay: Bool, isLoadingAutoplay: Bool = false) {
        var items: [Item] = []
        if !queue.history.isEmpty {
            items.append(Item(section: nil, entry: nil, index: 0))
            items.append(
                contentsOf: queue.history.enumerated().map { Item(section: nil, entry: $0.element, index: $0.offset) })
        }
        for (section, entries) in [
            (PlayQueue.Section.playingNext, queue.playingNext),
            (.continuePlaying, queue.continuePlaying),
            (.autoplay, autoplayRows),
        ] where section != .autoplay || showsAutoplay {
            items.append(Item(section: section, entry: nil, index: 0))
            items.append(
                contentsOf: entries.enumerated().map { Item(section: section, entry: $0.element, index: $0.offset) })
            if section == .autoplay, queue.isAutoplayOn, isLoadingAutoplay {
                items.append(
                    Item(section: .autoplay, entry: nil, index: entries.count, presentationID: .autoplayLoading))
            }
        }
        self.items = items
        isAutoplayOn = queue.isAutoplayOn
    }

    /// The first playable occurrence, retaining its section and original index for queue actions.
    var nextCard: Item? {
        items.first { $0.entry != nil && $0.section != nil && ($0.section != .autoplay || isAutoplayOn) }
    }

    /// The portrait presentation keeps reorder boundaries internally: the Up next label, then the card as the first
    /// song under the heading of the section it comes from, then only populated groups. Above the heading, a song
    /// just queued seemed to vanish from Playing Next once it was next.
    var nextCardItems: [Item] {
        let card = nextCard
        let remaining = items.filter { $0.id != card?.id }
        let populated = Set(remaining.compactMap { $0.entry != nil || $0.id == .autoplayLoading ? $0.section : nil })
        var result = Array(items.prefix { $0.section == nil })
        result.append(Item(section: .playingNext, entry: nil, index: 0, presentationID: .afterThat))
        if var card, let section = card.section {
            result.append(Item(section: section, entry: nil, index: 0))
            card.presentationID = .nextCard
            result.append(card)
        }
        result.append(
            contentsOf: remaining.filter { item in
                guard let section = item.section else { return false }
                if item.entry == nil, item.id == .header(section), section == card?.section { return false }
                return item.entry != nil || populated.contains(section)
            })
        return result
    }

    /// Restores the hidden boundaries and card occurrence before using the shared reorder planner.
    func moves(fromNextCardOrder finalOrder: [ID]) -> [Move] {
        let displayed = nextCardItems.map(\.id)
        guard finalOrder.count == displayed.count,
            Set(finalOrder).count == finalOrder.count,
            Set(finalOrder) == Set(displayed),
            let label = displayed.firstIndex(of: .afterThat)
        else { return [] }
        // A song dropped between the label and the card goes in front of the card's song: first in Playing Next.
        if let card = finalOrder.firstIndex(of: .nextCard), let dropLabel = finalOrder.firstIndex(of: .afterThat),
            dropLabel < card
        {
            let lifted = finalOrder[(dropLabel + 1)..<card].compactMap { id -> UUID? in
                if case .entry(let entryID) = id { return entryID }
                return nil
            }
            if !lifted.isEmpty {
                return lifted.reversed().map { Move(entryID: $0, section: .playingNext, index: 0) }
            }
        }
        // The label and the card under it never move.
        let controls = displayed.firstIndex(of: .nextCard) ?? label
        guard finalOrder.prefix(controls + 1) == displayed.prefix(controls + 1) else { return [] }
        let headers: ([ID]) -> [ID] = { order in
            order.filter {
                if case .header = $0 { return true }
                return false
            }
        }
        guard headers(finalOrder) == headers(displayed) else { return [] }

        var sections: [PlayQueue.Section: [ID]] = [:]
        if let card = nextCard, let section = card.section { sections[section] = [card.id] }
        // The rows right after the card belong to the card's own section, whose heading is above it.
        var section: PlayQueue.Section? = nextCard?.section
        for id in finalOrder.dropFirst(controls + 1) {
            switch id {
            case .header(let nextSection): section = nextSection
            case .entry:
                guard let section else { return [] }
                sections[section, default: []].append(id)
            case .autoplayLoading: break
            case .historyHeader, .historyEntry, .nextCard, .afterThat: return []
            }
        }
        var canonical = items.prefix { $0.section == nil }.map(\.id)
        for item in items where item.entry == nil && item.section != nil {
            canonical.append(item.id)
            if case .header(let section) = item.id { canonical.append(contentsOf: sections[section, default: []]) }
        }
        return moves(to: canonical)
    }

    /// Converts List's insertion offset to indices after removal, as required by `PlayQueue.move`.
    func moves(from source: IndexSet, to destination: Int) -> [Move] {
        let source = IndexSet(
            source.filter { items.indices.contains($0) && items[$0].section != nil && items[$0].entry != nil })
        let moving = source.compactMap { items.indices.contains($0) ? items[$0].entry : nil }
        guard !moving.isEmpty else { return [] }
        let remaining = items.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertion = min(max(0, destination - source.filter { $0 < destination }.count), remaining.count)
        guard let section = remaining.prefix(insertion).last(where: { $0.entry == nil })?.section else { return [] }
        let anchor = remaining.dropFirst(insertion).first(where: { $0.section == section && $0.entry != nil })?.entry?
            .id
        var sections: [PlayQueue.Section: [UUID]] = [:]
        for item in items {
            if let section = item.section, let entry = item.entry { sections[section, default: []].append(entry.id) }
        }
        var moves: [Move] = []
        for entry in moving {
            for sourceSection in [PlayQueue.Section.playingNext, .continuePlaying, .autoplay] {
                sections[sourceSection]?.removeAll { $0 == entry.id }
            }
            let entries = sections[section, default: []]
            let index = anchor.flatMap { entries.firstIndex(of: $0) } ?? entries.count
            sections[section, default: []].insert(entry.id, at: index)
            moves.append(Move(entryID: entry.id, section: section, index: index))
        }
        return moves
    }

    /// Where a song dropped at `index` of the section as it was shown belongs in the section as it is now: behind the
    /// same song. Songs that started, came or went during the drag have shifted the places.
    static func index(of entryID: UUID, droppedAt index: Int, in shown: [UUID], now: [UUID]) -> Int {
        let others = now.filter { $0 != entryID }
        let ahead = shown.prefix(index).last { $0 != entryID && others.contains($0) }
        return ahead.flatMap(others.firstIndex(of:)).map { $0 + 1 } ?? 0
    }

    /// Converts a complete final item order into moves without moving rows shifted by their neighbors.
    func moves(to finalOrder: [ID]) -> [Move] {
        let originalOrder = items.map(\.id)
        guard finalOrder.count == originalOrder.count,
            Set(finalOrder).count == finalOrder.count,
            Set(finalOrder) == Set(originalOrder),
            let firstUpcoming = originalOrder.firstIndex(of: .header(.playingNext)),
            finalOrder.prefix(firstUpcoming) == originalOrder.prefix(firstUpcoming),
            finalOrder[firstUpcoming] == .header(.playingNext)
        else { return [] }

        let headers: ([ID]) -> [ID] = { order in
            order.filter {
                switch $0 {
                case .entry, .historyEntry, .nextCard, .afterThat, .autoplayLoading: return false
                case .header, .historyHeader: return true
                }
            }
        }
        guard headers(finalOrder) == headers(originalOrder) else { return [] }

        let sectionOrder: [PlayQueue.Section] = [.playingNext, .continuePlaying, .autoplay]
        var originalSections: [UUID: PlayQueue.Section] = [:]
        var sections: [PlayQueue.Section: [UUID]] = [:]
        for item in items {
            if let section = item.section, let entry = item.entry {
                originalSections[entry.id] = section
                sections[section, default: []].append(entry.id)
            }
        }

        var finalSections: [PlayQueue.Section: [UUID]] = [:]
        var section: PlayQueue.Section?
        for id in finalOrder.dropFirst(firstUpcoming) {
            switch id {
            case .header(let nextSection):
                section = nextSection
            case .entry(let entryID):
                guard let section, originalSections[entryID] != nil else { return [] }
                finalSections[section, default: []].append(entryID)
            case .historyHeader, .historyEntry, .nextCard, .afterThat:
                return []
            case .autoplayLoading: break
            }
        }

        var moving = Set<UUID>()
        for section in sectionOrder {
            let finalEntries = finalSections[section, default: []]
            moving.formUnion(finalEntries.filter { originalSections[$0] != section })
            let staying = Set(finalEntries.filter { originalSections[$0] == section })
            let before = sections[section, default: []].filter { staying.contains($0) }
            let after = finalEntries.filter { staying.contains($0) }
            for change in after.difference(from: before).inferringMoves() {
                if case .remove(_, let entryID, _) = change { moving.insert(entryID) }
            }
        }

        var moves: [Move] = []
        for section in sectionOrder {
            var following: UUID?
            for entryID in finalSections[section, default: []].reversed() {
                defer { following = entryID }
                guard moving.contains(entryID) else { continue }
                for sourceSection in sectionOrder {
                    sections[sourceSection]?.removeAll { $0 == entryID }
                }
                let entries = sections[section, default: []]
                let index = following.flatMap { entries.firstIndex(of: $0) } ?? entries.count
                sections[section, default: []].insert(entryID, at: index)
                moves.append(Move(entryID: entryID, section: section, index: index))
            }
        }
        guard sectionOrder.allSatisfy({ sections[$0, default: []] == finalSections[$0, default: []] }) else {
            return []
        }
        return moves
    }
}

struct QueueListHeights: Equatable, Sendable {
    private let contextHeader: Double
    private let stackedButton: Double?

    let song: Double
    let header: Double

    init(subheadline: Double, footnote: Double, headline: Double, isAccessibilitySize: Bool) {
        // At accessibility sizes a song's name takes two lines, as few names fit into one there.
        song = max(54, ceil(subheadline * (isAccessibilitySize ? 2 : 1) + footnote) + 12)
        header = max(44, ceil(headline) + 16)
        contextHeader = max(44, ceil(headline + subheadline * (isAccessibilitySize ? 2 : 1)) + 14)
        stackedButton = isAccessibilitySize ? max(44, ceil(footnote) + 8) : nil
    }

    /// The row of Shuffle, Repeat and Autoplay. At accessibility sizes the buttons stand one above another, so
    /// the row grows with how many there are; sized for one line, they ran up over the song above and down over
    /// Playing Next.
    func buttons(count: Int) -> Double {
        guard let stackedButton else { return header + 10 }
        return stackedButton * Double(count) + 8 * Double(max(0, count - 1)) + 18
    }

    func continuePlaying(hasContext: Bool) -> Double {
        hasContext ? contextHeader : header
    }

    func historyHeight(rowCount: Int) -> Double {
        rowCount > 0 ? header + song * Double(rowCount) : 0
    }

    func historyOffsetDelta(from oldCount: Int, to newCount: Int) -> Double {
        historyHeight(rowCount: newCount) - historyHeight(rowCount: oldCount)
    }
}

/// How the queue's section labels pull a scroll to rest on them. A label takes a scroll that was going
/// to stop within reach of it, so letting go near one brings the list to rest with the label at the top; a flick
/// from `freeSpeed` up travels freely, and further than the reach from any label the list rests wherever it stops.
/// The reach is one song row: about two and a half pulled from too far away and got in the way of precise
/// scrolling.
/// Whether the queue's list may let a change wait: only while its pane isn't the one showing, and never its first
/// fill.
enum QueueListHold {
    /// - Parameters:
    ///   - isPresented: the queue's own pane is the one showing. Otherwise none of the list is on screen: the
    ///     pane stays mounted under the cover's page and the lyrics, but hidden.
    ///   - hasContent: the list has been filled once.
    static func holds(isPresented: Bool, hasContent: Bool) -> Bool {
        hasContent && !isPresented
    }

    /// `-SongbirdDebugNoQueueHold` (debug builds): the list follows every change at once, as it did before, to
    /// compare the two on the phone in one build.
    static let isOff: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-SongbirdDebugNoQueueHold")
        #else
        false
        #endif
    }()
}

enum QueueSnap {
    /// Test builds can try another reach in Settings › Test tuning; without a choice the standard reach holds.
    static let reachKey = "queueSnapReach"
    /// The reach, in song rows: one and a half, so a label pulls the way Apple Music's do; the two and a half of the
    /// first build pulled from so far that rows near a label couldn't be scrolled to precisely.
    static let standardReach = 1.5
    static var reachInRows: Double {
        #if DEBUG
        let chosen = UserDefaults.standard.double(forKey: reachKey)
        return chosen > 0 ? chosen : standardReach
        #else
        standardReach
        #endif
    }

    /// The speed at release, in points per millisecond, from which a flick is left alone.
    static let freeSpeed: CGFloat = 3.5

    /// Below this release speed there's no momentum to bend towards the label, so the list springs there instead.
    static let springSpeed: CGFloat = 0.3
    static let springDuration: TimeInterval = 0.45
    static let springDamping: CGFloat = 0.82

    static func springs(speed: CGFloat) -> Bool { abs(speed) < springSpeed }

    /// Where a scroll that would come to rest at `target` rests instead: the nearest of `stops` the list can reach,
    /// when it is within `reach` points. `limit`, the furthest the list scrolls, is a resting place of its own: with
    /// a short Autoplay list the end sat less than a reach below a label, every release snapped back to the label and
    /// the last songs could never be scrolled into view. Nil leaves the scroll alone.
    static func rest(target: CGFloat, speed: CGFloat, stops: [CGFloat], limit: CGFloat, reach: CGFloat) -> CGFloat? {
        guard abs(speed) < freeSpeed,
            let nearest = stops.filter({ $0 <= limit + 0.5 }).min(by: { abs($0 - target) < abs($1 - target) }),
            abs(nearest - target) <= reach, abs(nearest - target) < abs(limit - target)
        else { return nil }
        return nearest
    }
}

extension PlayQueue {
    func entries(in section: Section) -> [QueueEntry] {
        switch section {
        case .playingNext: playingNext
        case .continuePlaying: continuePlaying
        case .autoplay: autoplay
        }
    }
}
