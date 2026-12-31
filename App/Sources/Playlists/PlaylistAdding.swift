import Foundation
import Observation
import SongbirdModels

/// What adding songs from a playlist's own page asks of the server and of the rest of the app.
@MainActor
struct PlaylistAddingService {
    var changes: PlaylistSongAdds.Server
    var similar: PlaylistSuggestions.Source
    /// The songs from this place in the playlist to its end.
    var songs: @MainActor (_ startIndex: Int) async throws -> [PlayableTrack]
    var recent: @MainActor () async throws -> [LibraryTrack]
    var favorites: @MainActor () async throws -> [LibraryTrack]
    /// Tells the lists of playlists and the playlist's download that its songs changed.
    var announce: @MainActor () -> Void
    /// Shows a notice over whatever is on screen.
    var say: @MainActor (String) -> Void
}

/// Adding songs to the playlist that is open, from its own page. The sheet of Add Songs and the suggestions under the
/// playlist's songs send through the same queue, so songs keep the order they were tapped in on both.
@MainActor
@Observable
final class PlaylistAdding {
    var showsSheet = false {
        didSet { if oldValue, !showsSheet, adds?.isSending != true { announce() } }
    }
    /// The listener may change the playlist, and its server can be reached.
    private(set) var isOffered = false
    private(set) var playlist: PlaylistSummary?
    private(set) var adds: PlaylistSongAdds?
    let suggestions = PlaylistSuggestions()
    private(set) var isNearEnd = false
    /// Rises when the page's songs should be read again.
    private(set) var changes = 0

    private var known: PlaylistKnownSongs?
    @ObservationIgnored private(set) var service: PlaylistAddingService?
    @ObservationIgnored private var page = PlaylistPageSongs()
    /// The page's songs when it last had all of them, to tell which it lost since.
    @ObservationIgnored private var lastWhole: [PlaylistDetail.Entry] = []
    /// The farthest row that came on screen. The first rows do before the page has told how many there are.
    @ObservationIgnored private var farthestRow = -1
    /// Set from the first change until the rest of the app is told about it.
    @ObservationIgnored private var unannounced: PlaylistAddingService?
    @ObservationIgnored private var announcement: Task<Void, Never>?
    /// How far from its end the list starts looking for songs that go with it.
    private static let endDistance = 12

    /// The songs the playlist had when the sheet opened, as far as they are known.
    var held: PlaylistSongSet { known?.songs ?? PlaylistSongSet() }

    func open(_ playlist: PlaylistSummary, service: PlaylistAddingService) {
        // The first rows may have come on screen before this.
        if self.service != nil { farthestRow = -1 }
        self.playlist = playlist
        self.service = service
        suggestions.clear()
        isNearEnd = false
        let known = PlaylistKnownSongs(read: service.songs)
        known.start(from: page)
        self.known = known
        var server = service.changes
        server.had = { try await known.has($0.track) }
        let adds = PlaylistSongAdds(server: server)
        adds.finished = { [weak self] hasChanged, failed in
            if hasChanged { PlaylistChanges.record(playlist.id) }
            if let self {
                if hasChanged { unannounced = service }
                announceSoon()
            } else if hasChanged {
                service.announce()
            }
            let unseen = failed.filter { self?.isOnScreen($0) != true }
            guard !unseen.isEmpty else { return }
            service.say(
                unseen.contains { adds.mark(for: $0) == .addFailed }
                    ? PlaylistMarks.failure(for: [self?.playlist ?? playlist]) ?? ""
                    : String(localized: "Your change couldn't be saved. Try again."))
        }
        self.adds = adds
    }

    func show(_ page: PlaylistPageSongs) {
        self.page = page
        lookForEnd()
        // While the sheet is open only the sheet changes the playlist, and it has read it itself.
        if !showsSheet { known?.start(from: page) }
        guard page.isWhole else { return }
        forgetSongsTakenOut()
        lastWhole = page.entries
    }

    /// Songs added here and taken out on the page can be added again. While the sheet is open only the sheet changes
    /// the playlist, and songs read a moment ago may lack what it has added since.
    private func forgetSongsTakenOut() {
        guard !showsSheet, let adds, !adds.confirmed.isEmpty, !lastWhole.isEmpty else { return }
        let left = PlaylistSongSet(page.entries.map(\.song.track))
        let gone = PlaylistSongSet(lastWhole.map(\.song.track).filter { !left.holds($0) })
        if !gone.isEmpty { adds.forget(gone) }
    }

    /// An open sheet stays when the connection goes: what was typed isn't lost, and a song that fails says so.
    func offer(_ isOffered: Bool) { self.isOffered = isOffered }

    func rename(_ playlist: PlaylistSummary) { self.playlist = playlist }

    func rowAppeared(_ index: Int) {
        farthestRow = max(farthestRow, index)
        lookForEnd()
    }

    private func lookForEnd() {
        // Of a playlist still being read page by page, the last row isn't the end.
        guard !isNearEnd, page.isWhole, farthestRow >= 0, farthestRow >= page.entries.count - Self.endDistance
        else { return }
        isNearEnd = true
    }

    /// After a failure they are asked for when the page or the connection comes back, not again with every row.
    func loadSuggestions() async {
        guard let service else { return }
        await suggestions.load(for: page.entries.map(\.song.track), from: service.similar)
    }

    func showOtherSuggestions() async {
        guard let service else { return }
        await suggestions.showOthers(for: page.entries.map(\.song.track), from: service.similar)
        if suggestions.hasError { service.say(String(localized: "Couldn't load results")) }
    }

    /// The sheet opened. When the rest of a long playlist can't be read now, the first song added asks again.
    func readSongs() async {
        guard let known else { return }
        known.start(from: page)
        try? await known.readAll()
    }

    func mark(for song: LibraryTrack) -> PlaylistAddMark {
        adds?.mark(for: song.id) ?? (held.holds(song.track) ? .alreadyThere : .canAdd)
    }

    func tap(_ song: LibraryTrack) {
        guard mark(for: song) != .alreadyThere else { return }
        adds?.tap(song)
    }

    private func isOnScreen(_ songID: String) -> Bool {
        showsSheet || suggestions.shown.contains { $0.id == songID }
    }

    /// Reading a long playlist again takes many requests, so it waits until a run of quick taps is over, and while the
    /// sheet covers the page, until it closes.
    private func announceSoon() {
        announcement?.cancel()
        guard !showsSheet, let service = unannounced else { return }
        announcement = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(700))) != nil else { return }
            guard let self else { return service.announce() }
            if !showsSheet { announce() }
        }
    }

    /// Has the page and the other lists read the playlist again, if it changed since they last did.
    func announce() {
        announcement?.cancel()
        guard let service = unannounced else { return }
        unannounced = nil
        service.announce()
        changes += 1
    }
}
