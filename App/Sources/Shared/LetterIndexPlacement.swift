/// Resolves a letter to a section and its scroll anchor, including pages that only hold a window of songs.
enum LetterIndexNavigation {
    static let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init) + ["#"]

    struct Target: Equatable, Sendable {
        let letter: String
        let usesHeaderAnchor: Bool
    }

    static func target(
        for letter: String, in sections: [String], backwards: Bool = false, startsAtBeginning: Bool
    ) -> Target? {
        let requested = letters.firstIndex(of: letter) ?? 26
        let target: String?
        if backwards {
            target = sections.last { (letters.firstIndex(of: $0) ?? 26) <= requested } ?? sections.first
        } else {
            target = sections.first { (letters.firstIndex(of: $0) ?? 26) >= requested } ?? sections.last
        }
        guard let target else { return nil }
        return Target(letter: target, usesHeaderAnchor: startsAtBeginning && target == sections.first)
    }

    /// The letter a title files under: its first character without case or accent, or "#".
    static func letter(of title: String) -> String {
        let first = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1))
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).uppercased()
        return letters.contains(first) ? first : "#"
    }

    /// Whether a window of a list holds a letter's section from its first title on.
    ///
    /// The titles come in the server's order, which goes by its own sort names: a title can file under a letter
    /// far from where the server sorts it ("Électronique" after Z, a title with a leading article under its second
    /// word, one with a stray leading space at the very end). Such a stray must not pass for the letter's section,
    /// or a jump to H lands on two odd titles at the end of the list instead of on H. A window that starts partway
    /// through the list may also start partway through its first letter, unless the letter is known to start
    /// inside it (`knownStart`, the letter's position in the whole list).
    static func holdsSection(
        _ letter: String, titles: [String], windowStart: Int, knownStart: Int? = nil
    ) -> Bool {
        guard let rank = letters.firstIndex(of: letter), rank < 26 else {
            return titles.contains { self.letter(of: $0) == "#" }
        }
        var isFirstLetter = true
        for title in titles {
            let other = letters.firstIndex(of: self.letter(of: title)) ?? 26
            if other == rank {
                guard isFirstLetter, windowStart > 0 else { return true }
                return knownStart.map { $0 >= windowStart } ?? false
            }
            // Titles outside the alphabet sit at either end of the server's order and say nothing about it.
            guard other < 26 else { continue }
            guard other < rank else { return false }
            isFirstLetter = false
        }
        return false
    }

    /// The letter whose songs stand at the top of the list. `passed` holds the letter headings near the screen: true for
    /// one at or above the list's top edge, false for one below it. Nil when no heading is near: then the list is
    /// still under the letter it was under before.
    static func letterAtTop(passed: [String: Bool], order: [String]) -> String? {
        if let last = order.last(where: { passed[$0] == true }) { return last }
        guard let next = order.firstIndex(where: { passed[$0] == false }) else { return nil }
        return order[max(0, next - 1)]
    }

    /// Where the page for a letter starts: at the letter, or far enough back that a letter near the end of the
    /// list still comes with a full page. A page of one song couldn't be scrolled, so nothing before it ever
    /// loaded.
    static func pageStart(offset: Int, total: Int?, pageSize: Int) -> Int {
        guard let total else { return max(0, offset) }
        return max(0, min(offset, total - pageSize))
    }

    /// What the index draws in one letter's place.
    enum Mark: Equatable, Sendable {
        case letter, dot, none
    }

    /// Which letters the index draws when a letter gets `slot` points. A short list area, as on a phone on its
    /// side, has no room for all 27 and they ran into each other: then every second, third or later letter shows,
    /// with a dot midway between two, as the system's index does. Each still answers a finger. The `marked` letter
    /// always shows, and the index always ends in "#" unless the marked one stands too close to it.
    static func marks(slot: Double, letterHeight: Double, marked: String) -> [Mark] {
        guard slot > 0 else { return letters.map { _ in .none } }
        guard slot < letterHeight else { return letters.map { _ in .letter } }
        // Room for a dot between two letters that show.
        let stride = max(2, Int(((letterHeight * 1.6) / slot).rounded(.up)))
        let markedIndex = letters.firstIndex(of: marked)
        let last = letters.count - 1
        var shown = Set(Swift.stride(from: 0, through: last, by: stride))
        shown = shown.filter { $0 == last || Double(last - $0) * slot >= letterHeight }
        shown.insert(last)
        if let markedIndex {
            shown = shown.filter { abs(Double($0 - markedIndex)) * slot >= letterHeight }
            shown.insert(markedIndex)
        }
        var marks = letters.indices.map { shown.contains($0) ? Mark.letter : .none }
        let ordered = shown.sorted()
        for (first, second) in zip(ordered, ordered.dropFirst()) {
            // Half a letter and the dot's own room on each side.
            guard Double(second - first) * slot >= letterHeight * 1.5 else { continue }
            marks[(first + second) / 2] = .dot
        }
        return marks
    }
}

#if canImport(UIKit)
import DesignSystem
import Observation
import SwiftUI

/// How far a page's letter index sits below its sort controls. The controls move with every scroll
/// frame near the top, so the value lives apart from the page and only the index lays out again.
@MainActor
@Observable
final class LetterIndexInset {
    var top: CGFloat = 52
    /// Where the index stood when a finger landed on it. Held until the finger lifts: an index that followed the
    /// header while its own jumps scrolled the header away moved the letters under the finger, which jumped again.
    var heldTop: CGFloat?
}

/// The letter a page's index marks: the one the list stands under. The headings say when they pass the top of the list
/// (`tellsLetterIndex`), which costs a scroll nothing between two letters. The value lives apart from the page, so only
/// the index draws again.
@MainActor
@Observable
final class LetterIndexMark {
    private(set) var letter = "A"
    @ObservationIgnored private var passed: [String: Bool] = [:]
    @ObservationIgnored private var order: [String] = []
    /// The letter a jump went to. It stays marked although the last letters can't reach the top of the list, until the
    /// list is scrolled by hand or has moved on.
    @ObservationIgnored private var jumped: String?

    func heading(_ letter: String, hasPassed: Bool, order: [String]) {
        self.order = order
        passed[letter] = hasPassed
        follow()
    }

    func headingLeft(_ letter: String) {
        passed[letter] = nil
        if jumped == letter { jumped = nil }
    }

    func jump(to letter: String) {
        jumped = letter
        self.letter = letter
    }

    func scrolledByHand() {
        jumped = nil
        follow()
    }

    /// A new list or order, which starts at its first letter.
    func start(at letter: String) {
        jumped = nil
        self.letter = letter
    }

    private func follow() {
        guard jumped == nil, let top = LetterIndexNavigation.letterAtTop(passed: passed, order: order),
            top != letter
        else { return }
        letter = top
    }
}

extension View {
    /// On a letter's heading: tells the page's index when it reaches the top of the list or comes back below it.
    /// `top` is the list's top edge on the screen; a heading that a jump brought there counts as passed.
    func tellsLetterIndex(
        _ mark: LetterIndexMark, letter: String, top: @escaping @Sendable () -> CGFloat,
        order: @escaping @MainActor () -> [String]
    ) -> some View {
        onGeometryChange(for: Bool.self) { heading in
            heading.frame(in: .global).minY < top() + 40
        } action: { hasPassed in
            mark.heading(letter, hasPassed: hasPassed, order: order())
        }
        .onDisappear { mark.headingLeft(letter) }
    }
}

/// Places a letter index under the page's header, centred in the list below it, reading the moving inset itself.
struct LetterIndexPlacement<Index: View>: View {
    let inset: LetterIndexInset
    let availableHeight: CGFloat
    var maximumHeight: CGFloat = LetterIndexBar.fullHeight
    @ViewBuilder let index: (CGFloat) -> Index
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let top = inset.heldTop ?? inset.top
        let space = max(44, availableHeight - top)
        let height = max(44, min(maximumHeight, space))
        index(height)
            .padding(.top, top + (space - height) / 2)
            // After a scrub, the index glides to its place under the header instead of jumping.
            .animation(reduceMotion ? nil : SongbirdMotion.large, value: inset.heldTop == nil)
    }
}

/// The A–Z slider shared by Artists and Songs: the letters that fit in grey, the current one marked, letters with
/// nothing under them faded, and a big letter beside the thumb while dragging, since the thumb covers the strip.
struct LetterIndexBar: View {
    static let letters = LetterIndexNavigation.letters
    /// About 18 pt a letter when the list has the room.
    static let fullHeight: CGFloat = 27 * 18

    let height: CGFloat
    let mark: LetterIndexMark
    /// Holds the index still under the finger while it drags.
    let inset: LetterIndexInset
    /// Letters with something under them; nil when the page can't know yet, so none are faded.
    var available: Set<String>?
    /// Called once for each new letter the finger reaches; `glides` is true for a letter close to the last one,
    /// so a slow drag scrolls the list smoothly, while a fast one lands at once instead of animating past every row.
    let select: @MainActor (_ letter: String, _ glides: Bool) -> Void
    /// VoiceOver's swipe up or down: +1 for the next letter, -1 for the one before.
    let step: @MainActor (Int) -> Void
    @State private var dragged: String?
    @State private var dragY: CGFloat = 0
    @ScaledMetric(relativeTo: .caption2) private var letterSize = 11
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let slot = height / CGFloat(Self.letters.count)
        let marked = dragged ?? mark.letter
        let letterHeight = letterSize + 1
        let marks = LetterIndexNavigation.marks(slot: slot, letterHeight: letterHeight, marked: marked)
        let pill = max(slot, letterHeight + 2)
        VStack(spacing: 0) {
            ForEach(Array(zip(Self.letters, marks)), id: \.0) { letter, mark in
                let isMarked = letter == marked
                Group {
                    switch mark {
                    case .letter:
                        Text(letter)
                            .font(
                                .system(
                                    size: isMarked ? letterSize + 1 : letterSize,
                                    weight: isMarked ? .bold : .semibold)
                            )
                            .foregroundStyle(isMarked ? AnyShapeStyle(SongbirdColor.onAccent) : letterStyle(letter))
                            .fixedSize()
                    case .dot:
                        Circle().fill(.tertiary).frame(width: 3, height: 3)
                    case .none:
                        Color.clear
                    }
                }
                .frame(width: 16, height: slot)
                .background {
                    if isMarked {
                        RoundedRectangle(cornerRadius: min(7, pill / 2), style: .continuous)
                            .fill(SongbirdColor.accent)
                            .frame(height: pill)
                    }
                }
            }
        }
        .padding(.trailing, 6)
        .frame(width: 44, height: height, alignment: .trailing)
        .contentShape(.rect)
        .overlay(alignment: .topTrailing) {
            if let dragged {
                Text(dragged)
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 84, height: 84)
                    .glassEffect(.regular, in: .rect(cornerRadius: SongbirdRadius.cardLarge))
                    .offset(x: -56, y: min(max(0, dragY - 42), height - 84))
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quickOut, value: dragged == nil)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if inset.heldTop == nil { inset.heldTop = inset.top }
                    dragY = value.location.y
                    let index = min(Self.letters.count - 1, max(0, Int(value.location.y / slot)))
                    let letter = Self.letters[index]
                    // Every touch move reports the letter again; only a new one jumps.
                    guard letter != dragged else { return }
                    let previous = dragged.flatMap { Self.letters.firstIndex(of: $0) }
                    dragged = letter
                    select(letter, previous.map { abs(index - $0) <= 2 } ?? false)
                }
                .onEnded { _ in
                    dragged = nil
                    inset.heldTop = nil
                }
        )
        // Like the system index, a scrub ticks once per letter.
        .sensoryFeedback(.selection, trigger: dragged) { _, new in new != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Jump to Letter")
        .accessibilityValue(mark.letter)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }

    private func letterStyle(_ letter: String) -> AnyShapeStyle {
        if let available, !available.contains(letter) { return AnyShapeStyle(.quaternary) }
        return AnyShapeStyle(.secondary)
    }
}
#endif
