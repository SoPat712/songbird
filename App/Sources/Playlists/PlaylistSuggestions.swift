import Foundation
import Observation
import SongbirdModels

/// Songs that go with a playlist, five at a time.
@MainActor
@Observable
final class PlaylistSuggestions {
    /// Asks the server for songs like the seeds; it may leave out the excluded ids itself.
    typealias Source = @MainActor (_ seeds: [PlayableTrack], _ excluding: [String]) async throws -> [PlayableTrack]

    static let pageSize = 5

    private(set) var shown: [PlayableTrack] = []
    private(set) var isLoading = false
    /// The last request for others failed; the songs on screen stayed.
    private(set) var hasError = false

    /// Found and not shown yet, best first.
    @ObservationIgnored private var waiting: [PlayableTrack] = []
    /// Shown since the playlist was opened, so that "others" means others.
    @ObservationIgnored private var offered = PlaylistSongSet()
    @ObservationIgnored private var offeredIDs: [String] = []
    @ObservationIgnored private var round = 0
    /// How many songs the list had when the server knew nothing that goes with it: asked again only for another list.
    @ObservationIgnored private var emptyFor: Int?
    @ObservationIgnored private var request = UUID()

    func clear() {
        request = UUID()
        shown = []
        isLoading = false
        hasError = false
        waiting = []
        offered = PlaylistSongSet()
        offeredIDs = []
        round = 0
        emptyFor = nil
    }

    /// The first five. Does nothing once there are some; asks again after it failed.
    func load(for playlist: [PlayableTrack], from source: Source) async {
        guard shown.isEmpty, !isLoading, emptyFor != playlist.count else { return }
        await showOthers(for: playlist, from: source)
        if shown.isEmpty, !hasError, !Task.isCancelled { emptyFor = playlist.count }
    }

    /// Puts five others in place of the ones on screen.
    func showOthers(for playlist: [PlayableTrack], from source: Source) async {
        guard !isLoading, !playlist.isEmpty else { return }
        let current = UUID()
        request = current
        isLoading = true
        defer { if request == current { isLoading = false } }
        hasError = false
        let round = round
        // Off the main thread: a list can have thousands of songs, and it is being scrolled.
        let (held, seeds) = await Task.detached(priority: .userInitiated) {
            (PlaylistSongSet(playlist), PlaylistSuggestionPicks.seeds(from: playlist, round: round))
        }.value
        guard request == current, !Task.isCancelled else { return }
        waiting.removeAll { held.hasVersion(of: $0) }
        if waiting.count < Self.pageSize {
            do {
                let found = try await source(seeds, offeredIDs + playlist.map(\.id))
                guard request == current, !Task.isCancelled else { return }
                self.round += 1
                waiting = PlaylistSuggestionPicks.fresh(waiting + found, besides: held, offered: offered)
                if waiting.isEmpty {
                    // Everything the server has for this list was shown: the round begins again.
                    offered = PlaylistSongSet(shown)
                    offeredIDs = shown.map(\.id)
                    waiting = PlaylistSuggestionPicks.fresh(found, besides: held, offered: offered)
                }
            } catch {
                guard request == current, !Task.isCancelled else { return }
                hasError = true
                return
            }
        }
        let page = PlaylistSuggestionPicks.page(from: waiting, count: Self.pageSize)
        guard !page.isEmpty else { return }
        show(page)
    }

    /// The song went into the playlist: the next one takes its place.
    func makeWay(_ songID: String) {
        waiting.removeAll { $0.id == songID }
        guard let index = shown.firstIndex(where: { $0.id == songID }) else { return }
        let others = shown.filter { $0.id != songID }
        if let next = PlaylistSuggestionPicks.page(from: waiting, count: 1, beside: others).first {
            var page = shown
            page[index] = next
            show(page)
        } else {
            shown.remove(at: index)
        }
    }

    /// The best of what was found, more than a page of it, for the sheet that adds songs.
    func best(_ count: Int) -> [PlayableTrack] {
        shown + PlaylistSuggestionPicks.page(from: waiting, count: max(0, count - shown.count), beside: shown)
    }

    private func show(_ page: [PlayableTrack]) {
        shown = page
        let ids = Set(page.map(\.id))
        waiting.removeAll { ids.contains($0.id) }
        for song in page where !offeredIDs.contains(song.id) {
            offered.insert(song)
            offeredIDs.append(song.id)
        }
    }
}

/// Which songs are asked about, and which of the answers are shown.
enum PlaylistSuggestionPicks {
    static let mostSeeds = 3
    private static let mostByOneArtist = 2

    /// Songs from all over the list, each by another artist where it has several. Every round asks about others.
    static func seeds(from playlist: [PlayableTrack], round: Int) -> [PlayableTrack] {
        var artists: Set<String> = []
        var songs: Set<String> = []
        let once = playlist.filter { songs.insert($0.id).inserted }
        let varied = once.filter { artists.insert(PlaylistSongSet.artist(of: $0)).inserted }
        let choices = varied.count >= mostSeeds ? varied : once
        let count = min(mostSeeds, choices.count)
        return (0..<count).map { choices[(round + $0 * choices.count / count) % choices.count] }
    }

    /// Songs suggested for several seeds first, then the best of each in turn, so that no one song decides the list.
    static func blend(_ lists: [[PlayableTrack]]) -> [PlayableTrack] {
        var places: [String: (count: Int, best: Int, order: Int, song: PlayableTrack)] = [:]
        for list in lists {
            var counted: Set<String> = []
            for (rank, song) in list.enumerated() where counted.insert(song.id).inserted {
                let known = places[song.id]
                places[song.id] = (
                    (known?.count ?? 0) + 1, min(known?.best ?? rank, rank), known?.order ?? places.count, song
                )
            }
        }
        return places.values.sorted { ($1.count, $0.best, $0.order) < ($0.count, $1.best, $1.order) }.map(\.song)
    }

    /// What can be offered: nothing the list has, nothing shown before, and no song twice.
    static func fresh(
        _ songs: [PlayableTrack], besides playlist: PlaylistSongSet, offered: PlaylistSongSet
    ) -> [PlayableTrack] {
        var seen = offered
        return songs.filter { song in
            guard !playlist.hasVersion(of: song), !seen.hasVersion(of: song) else { return false }
            seen.insert(song)
            return true
        }
    }

    /// The next songs to show, at most two by one artist, counting those they stand beside.
    static func page(
        from songs: [PlayableTrack], count: Int, beside others: [PlayableTrack] = []
    ) -> [PlayableTrack] {
        var perArtist = Dictionary(grouping: others, by: PlaylistSongSet.artist).mapValues(\.count)
        var page: [PlayableTrack] = []
        for song in songs where page.count < count {
            let artist = PlaylistSongSet.artist(of: song)
            guard perArtist[artist, default: 0] < mostByOneArtist else { continue }
            perArtist[artist, default: 0] += 1
            page.append(song)
        }
        return page
    }
}
