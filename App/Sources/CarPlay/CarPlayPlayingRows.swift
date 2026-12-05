import CarPlay
import CarPlayContent

/// Marks the row of whatever is playing in every car list on screen, and moves the mark when the song or its
/// collection changes. Only the rows that change are touched; no list is rebuilt.
@MainActor
final class CarPlayPlayingRows {
    private struct List {
        weak var template: CPListTemplate?
        let sections: [[CarPlayRow]]
        var marked: [CPListItem]
    }

    private var lists: [ObjectIdentifier: List] = [:]
    private var nowPlaying = CarPlayNowPlaying(trackID: nil, context: nil)

    /// Follows a list's current rows, replacing the rows it had before.
    func register(_ sections: [[CarPlayRow]], for template: CPListTemplate) {
        lists = lists.filter { $0.value.template != nil }
        var list = List(template: template, sections: sections, marked: [])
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
        let playing = list.sections.compactMap { rows in
            CarPlayPlayingRow.index(in: rows.map(\.key), nowPlaying: nowPlaying).map { rows[$0].item }
        }
        for item in list.marked where !playing.contains(where: { $0 === item }) { item.isPlaying = false }
        for item in playing where !item.isPlaying { item.isPlaying = true }
        list.marked = playing
    }
}
