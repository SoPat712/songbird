import Foundation
import Observation
import SongbirdModels

/// The playlists marked in Add to Playlist, in the order they were tapped, and what came of adding to them.
@MainActor
@Observable
final class PlaylistMarks {
    enum Outcome: Equatable, Sendable {
        case added
        /// It had every song already.
        case nothingToAdd
        case failed
    }

    private(set) var marked: [PlaylistSummary] = []
    /// Everything added to while the sheet is open, over more than one try.
    private(set) var added: [PlaylistSummary] = []
    private(set) var failed: [PlaylistSummary] = []

    var isEmpty: Bool { marked.isEmpty }

    func isMarked(_ playlistID: String) -> Bool { marked.contains { $0.id == playlistID } }

    func toggle(_ playlist: PlaylistSummary) {
        if isMarked(playlist.id) { unmark(playlist.id) } else { marked.append(playlist) }
    }

    func unmark(_ playlistID: String) { marked.removeAll { $0.id == playlistID } }

    /// A playlist made for the songs counts with the marked ones.
    func noteAdded(_ playlist: PlaylistSummary) { added.append(playlist) }

    func clear() {
        marked = []
        added = []
        failed = []
    }

    /// Adds to every marked playlist, all of them at once: they don't depend on each other, so one that fails leaves the
    /// others as they are, and stays marked for another try. `add` gives nil when the sheet moved on meanwhile.
    func addToAll(_ add: @escaping @MainActor (PlaylistSummary) async -> Outcome?) async {
        let playlists = marked
        failed = []
        let outcomes = await withTaskGroup(of: (String, Outcome?).self) { group in
            for playlist in playlists { group.addTask { (playlist.id, await add(playlist)) } }
            var outcomes: [String: Outcome] = [:]
            for await (id, outcome) in group { outcomes[id] = outcome }
            return outcomes
        }
        for playlist in playlists {
            switch outcomes[playlist.id] {
            case .added:
                added.append(playlist)
                unmark(playlist.id)
            case .nothingToAdd: unmark(playlist.id)
            case .failed: failed.append(playlist)
            case nil: break
            }
        }
    }

    /// Names the one playlist, or says how many.
    static func notice(for added: [PlaylistSummary]) -> String? {
        guard let first = added.first else { return nil }
        return added.count == 1
            ? String(localized: "Added to \(first.name)")
            : String(
                localized: "Added to \(added.count) playlists",
                comment: "Shown after songs were added to two playlists or more.")
    }

    static func failure(for failed: [PlaylistSummary]) -> String? {
        guard !failed.isEmpty else { return nil }
        return String(
            localized: "The songs couldn't be added to \(failed.map(\.name).formatted(.list(type: .and))). Try again.")
    }
}
