import CarPlay
import CarPlayContent

/// Marks whatever is playing in every car list on screen, and moves the mark when the song or its collection changes.
/// Only what changes is touched; no list is rebuilt.
@MainActor
final class CarPlayPlayingRows {
    private struct List {
        weak var template: CPListTemplate?
        let groups: [[CarPlayTile]]
        var marked: [CarPlayTile]
    }

    private var lists: [ObjectIdentifier: List] = [:]
    private var nowPlaying = CarPlayNowPlaying(trackID: nil, context: nil)

    /// Follows what a list shows now, replacing what it had before. One of each group is marked at most.
    func register(_ groups: [[CarPlayTile]], for template: CPListTemplate) {
        lists = lists.filter { $0.value.template != nil }
        var list = List(template: template, groups: groups, marked: [])
        mark(&list)
        lists[ObjectIdentifier(template)] = list
    }

    func update(_ nowPlaying: CarPlayNowPlaying) {
        guard nowPlaying != self.nowPlaying else { return }
        self.nowPlaying = nowPlaying
        for id in Array(lists.keys) {
            guard var list = lists[id], list.template != nil else {
                lists[id] = nil
                continue
            }
            mark(&list)
            lists[id] = list
        }
    }

    private func mark(_ list: inout List) {
        let playing = list.groups.compactMap { tiles in
            CarPlayPlayingRow.index(in: tiles.map(\.key), nowPlaying: nowPlaying).map { tiles[$0] }
        }
        for tile in list.marked where !playing.contains(where: { $0 === tile }) { tile.isPlaying = false }
        for tile in playing where !tile.isPlaying { tile.isPlaying = true }
        list.marked = playing
    }
}
