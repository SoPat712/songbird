import DesignSystem
import Foundation
import Observation
import SwiftUI

/// One thing a swipe on a song row can do.
/// The raw values are what Settings saves, so one is never changed.
///
/// The queue's two actions are Apple Music's: Play Last puts the song at the end of the listener's own queue, ahead
/// of the rest of the album or playlist; Play Next puts it first. Both are on by default, and either can be taken
/// off in Settings › Swipe actions.
enum SongSwipeAction: String, CaseIterable, Identifiable, Sendable {
    case playLast
    case playNext
    case favorite, addToLibrary, addToPlaylist, goToAlbum, goToArtist, download, startRadio
    case songDetails

    var id: String { rawValue }

    /// The action's name in Settings and for VoiceOver. A row says something closer where the song calls for it
    /// ("Unfavorite", "Remove Download").
    var title: String {
        switch self {
        case .playLast: String(localized: "Play Last")
        case .playNext: String(localized: "Play Next")
        case .favorite: String(localized: "Favorite")
        case .addToLibrary: String(localized: "Add to Library")
        case .addToPlaylist: String(localized: "Add to Playlist")
        case .goToAlbum: String(localized: "Go to Album")
        case .goToArtist: String(localized: "Go to Artist")
        case .download: String(localized: "Download")
        case .startRadio: String(localized: "Start Radio")
        case .songDetails: String(localized: "Song Details")
        }
    }

    /// The same glyphs as the long-press menu, except Add to Library, which is Apple Music's plus.
    var symbol: String {
        switch self {
        case .playLast: "text.line.last.and.arrowtriangle.forward"
        case .playNext: "text.line.first.and.arrowtriangle.forward"
        case .favorite: "star"
        case .addToLibrary: "plus"
        case .addToPlaylist: "text.badge.plus"
        case .goToAlbum: "square.stack"
        case .goToArtist: "person"
        case .download: "arrow.down.circle"
        case .startRadio: "dot.radiowaves.left.and.right"
        case .songDetails: "info.circle"
        }
    }

    /// The pill's color. The queue's two keep Apple Music's: Play Last orange, Play Next purple (Songbird's accent),
    /// wherever they show; the rest are told apart by colors of about the same weight, so a white glyph reads on each.
    var tint: Color {
        switch self {
        case .playLast: .orange
        case .playNext: SongbirdColor.accent
        case .favorite: .pink
        case .addToLibrary: .blue
        case .addToPlaylist: .teal
        case .goToAlbum: .purple
        case .goToArtist: .brown
        case .download: .green
        case .startRadio: .cyan
        case .songDetails: .gray
        }
    }

    /// Apple Music draws Add to Library as a dark pill with the plus in color, not a colored pill.
    var showsTintedGlyph: Bool { self == .addToLibrary }
}

/// Which actions a swipe has on each side of a song row, in order, and none on both. The first action of a side is the
/// one at the screen's edge, and the one a long swipe runs. A row shows the first two its server can do
/// (`shown(on:where:)`), so a side may hold more: what one server lacks stays saved for the next.
struct SongSwipeSettings: Equatable, Sendable {
    enum Side: String, CaseIterable, Identifiable, Sendable {
        /// The row's leading edge, shown by swiping toward the trailing one (to the right in English).
        case leading
        case trailing

        var id: String { rawValue }
    }

    /// Two shown a side: with three the swipe grew too big.
    static let limit = 2
    static let leadingKey = "songSwipe.leading"
    static let trailingKey = "songSwipe.trailing"

    /// Apple Music's sides: Play Last and Play Next on one (Play Last at the edge, where a long swipe runs it), Add to
    /// Library and Download on the other. With nothing queued yet the two do the same, and Play Next stands alone in
    /// Play Last's place. Favorite can be chosen in Settings.
    static let standard = SongSwipeSettings(
        leading: [.playLast, .playNext], trailing: [.addToLibrary, .download]
    )

    private(set) var leading: [SongSwipeAction]
    private(set) var trailing: [SongSwipeAction]

    /// Takes the lists as they come, each action once, the leading side first.
    init(leading: [SongSwipeAction], trailing: [SongSwipeAction]) {
        let kept = Self.unrepeated(leading, without: [])
        self.leading = kept
        self.trailing = Self.unrepeated(trailing, without: kept)
    }

    /// The saved sides. A side never saved gets its default; one saved empty stays empty. Raw values this build
    /// doesn't know (an action from a newer one) are dropped.
    init(defaults: UserDefaults) {
        self.init(
            leading: Self.read(Self.leadingKey, from: defaults) ?? Self.standard.leading,
            trailing: Self.read(Self.trailingKey, from: defaults) ?? Self.standard.trailing
        )
    }

    subscript(side: Side) -> [SongSwipeAction] {
        switch side {
        case .leading: leading
        case .trailing: trailing
        }
    }

    /// What a row shows on a side: its first two actions the server can do.
    func shown(on side: Side, where isOffered: (SongSwipeAction) -> Bool) -> [SongSwipeAction] {
        Array(self[side].filter(isOffered).prefix(Self.limit))
    }

    /// Both sides as a server's rows show them, which is also how Settings lists them.
    func shown(where isOffered: (SongSwipeAction) -> Bool) -> SongSwipeSettings {
        SongSwipeSettings(
            leading: shown(on: .leading, where: isOffered), trailing: shown(on: .trailing, where: isOffered))
    }

    /// Changes the sides as they are shown. An action that isn't shown keeps its place on its side, unless the change
    /// put it somewhere itself.
    mutating func changeShown(
        where isOffered: (SongSwipeAction) -> Bool, _ change: (inout SongSwipeSettings) -> Void
    ) {
        let before = shown(where: isOffered)
        var after = before
        change(&after)
        for side in Side.allCases {
            var actions = after[side]
            for (index, action) in self[side].enumerated()
            where before.side(of: action) == nil && after.side(of: action) == nil {
                actions.insert(action, at: min(index, actions.count))
            }
            set(actions, on: side)
        }
    }

    /// The actions on neither side, in the enum's order: what Settings offers to add.
    var unused: [SongSwipeAction] {
        SongSwipeAction.allCases.filter { !leading.contains($0) && !trailing.contains($0) }
    }

    func side(of action: SongSwipeAction) -> Side? {
        if leading.contains(action) { return .leading }
        if trailing.contains(action) { return .trailing }
        return nil
    }

    /// Puts an action that is on neither side in another's place, so a full side can be changed without taking
    /// something off first. Returns whether anything changed.
    @discardableResult
    mutating func replace(_ action: SongSwipeAction, with other: SongSwipeAction) -> Bool {
        guard let side = side(of: action), self.side(of: other) == nil,
            let index = self[side].firstIndex(of: action)
        else { return false }
        var actions = self[side]
        actions[index] = other
        set(actions, on: side)
        return true
    }

    func canAdd(to side: Side) -> Bool {
        self[side].count < Self.limit
    }

    /// Puts an action at the end of a side, taking it off the other side if it was there. False, with nothing
    /// changed, when the side is full.
    @discardableResult
    mutating func add(_ action: SongSwipeAction, to side: Side) -> Bool {
        if self[side].contains(action) { return true }
        guard canAdd(to: side) else { return false }
        remove(action)
        set(self[side] + [action], on: side)
        return true
    }

    mutating func remove(_ action: SongSwipeAction) {
        leading.removeAll { $0 == action }
        trailing.removeAll { $0 == action }
    }

    /// Moves an action up (negative) or down its own side, stopping at the ends.
    mutating func move(_ action: SongSwipeAction, by steps: Int) {
        guard let side = side(of: action) else { return }
        var actions = self[side]
        guard let index = actions.firstIndex(of: action) else { return }
        let target = min(actions.count - 1, max(0, index + steps))
        guard target != index else { return }
        actions.remove(at: index)
        actions.insert(action, at: target)
        set(actions, on: side)
    }

    /// A list's drag to reorder, with the offsets `onMove` gives.
    mutating func move(on side: Side, fromOffsets source: IndexSet, toOffset destination: Int) {
        var actions = self[side]
        let moving = source.filter { actions.indices.contains($0) }.map { actions[$0] }
        guard !moving.isEmpty else { return }
        let target = max(0, min(actions.count, destination))
        // The destination counts the rows being moved; they leave before the others are counted again.
        let insertion = target - source.filter { $0 < target }.count
        actions.removeAll { moving.contains($0) }
        actions.insert(contentsOf: moving, at: max(0, min(actions.count, insertion)))
        set(actions, on: side)
    }

    func save(to defaults: UserDefaults) {
        defaults.set(leading.map(\.rawValue), forKey: Self.leadingKey)
        defaults.set(trailing.map(\.rawValue), forKey: Self.trailingKey)
    }

    private mutating func set(_ actions: [SongSwipeAction], on side: Side) {
        switch side {
        case .leading: leading = actions
        case .trailing: trailing = actions
        }
    }

    private static func unrepeated(
        _ actions: [SongSwipeAction], without taken: [SongSwipeAction]
    ) -> [SongSwipeAction] {
        var kept: [SongSwipeAction] = []
        for action in actions where !taken.contains(action) && !kept.contains(action) {
            kept.append(action)
        }
        return kept
    }

    private static func read(_ key: String, from defaults: UserDefaults) -> [SongSwipeAction]? {
        defaults.stringArray(forKey: key)?.compactMap {
            SongSwipeAction(rawValue: $0)
        }
    }
}

/// The swipe settings every song row reads, so a change in Settings shows at once on the rows behind it.
@MainActor
@Observable
final class SongSwipeSettingsStore {
    static let shared = SongSwipeSettingsStore()

    private(set) var settings: SongSwipeSettings
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = SongSwipeSettings(defaults: defaults)
    }

    /// Changes the sides as a server shows them and saves the whole; a change that changes nothing saves nothing.
    func update(
        where isOffered: (SongSwipeAction) -> Bool, _ change: (inout SongSwipeSettings) -> Void
    ) {
        var changed = settings
        changed.changeShown(where: isOffered, change)
        save(changed)
    }

    func reset() {
        save(.standard)
    }

    private func save(_ changed: SongSwipeSettings) {
        guard changed != settings else { return }
        settings = changed
        changed.save(to: defaults)
    }
}

#if os(iOS)
extension SongRowSwipeButton {
    /// An action's pill. A row passes its own title, glyph or color where the song changes them ("Unfavorite",
    /// a red Remove Download), and says when the action can't run for it.
    init(
        _ action: SongSwipeAction, title: String? = nil, symbol: String? = nil, tint: Color? = nil,
        isEnabled: Bool = true, allowsFullSwipe: Bool = true, isDestructive: Bool = false,
        perform: @escaping @MainActor () -> Void
    ) {
        self.init(
            id: action.rawValue, title: title ?? action.title, symbol: symbol ?? action.symbol,
            tint: tint ?? action.tint, style: action.showsTintedGlyph ? .glyph : .filled,
            isEnabled: isEnabled, allowsFullSwipe: allowsFullSwipe, isDestructive: isDestructive, action: perform
        )
    }
}
#endif
