import Observation
import SongbirdModels
import SwiftUI

/// Songs picked on one page to act on together: play them, queue them, add them to a playlist, favorite or download
/// them. A page that offers it puts one in its environment (`songSelectionHost`); every song row there then has
/// Select in its menu, and while selecting a tap picks the row instead of playing it.
@MainActor
@Observable
final class SongSelection {
    private(set) var isSelecting = false
    /// The picked songs by id. A song a page lists twice is one pick.
    private(set) var picked: [String: LibraryTrack] = [:]
    /// The page's songs in its order, for Select All and to keep the picks in the page's order.
    @ObservationIgnored var pageSongs: [LibraryTrack] = []

    var count: Int { picked.count }

    /// The picked songs in the page's order; one picked and then scrolled out of a reloaded page keeps its place last.
    var songs: [LibraryTrack] {
        var seen: Set<String> = []
        let inPage = pageSongs.filter { picked[$0.id] != nil && seen.insert($0.id).inserted }
        return inPage + picked.values.filter { !seen.contains($0.id) }.sorted { $0.id < $1.id }
    }

    var allArePicked: Bool { !pageSongs.isEmpty && pageSongs.allSatisfy { picked[$0.id] != nil } }

    func isPicked(_ id: String) -> Bool { picked[id] != nil }

    /// Starts selecting with the song whose menu offered it.
    func begin(with song: LibraryTrack) {
        picked = [song.id: song]
        isSelecting = true
    }

    func toggle(_ song: LibraryTrack) {
        if picked[song.id] == nil { picked[song.id] = song } else { picked[song.id] = nil }
    }

    func toggleAll() {
        if allArePicked {
            picked = [:]
        } else {
            for song in pageSongs { picked[song.id] = song }
        }
    }

    func end() {
        isSelecting = false
        picked = [:]
    }
}

extension EnvironmentValues {
    @Entry var songSelection: SongSelection?
}
