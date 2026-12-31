import DesignSystem
import Foundation
import Observation
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// What adding songs from a playlist's own page asks of the server.
@MainActor
struct PlaylistAddingService {
    var changes: PlaylistSongAdds.Server
    var similar: PlaylistSuggestions.Source
    /// The songs from this place in the playlist to its end.
    var songs: @MainActor (_ startIndex: Int) async throws -> [PlayableTrack]
    var recent: @MainActor () async throws -> [LibraryTrack]
    var favorites: @MainActor () async throws -> [LibraryTrack]

    /// Songs asked for at once, enough for several pages of five after what can't be offered is left out.
    private static let similarSongs = 40
    /// As many as allstarr takes.
    private static let mostExcluded = 200

    /// Asks the connection there is when it is needed: the server's address may change while the page is open. Another
    /// account gets none of this.
    init(playlistID: String, accounts: AccountManager) {
        let accountID = accounts.currentAccountId
        func connection() throws -> MusicAccountConnection {
            guard accounts.currentAccountId == accountID, let connection = accounts.currentMusicConnection else {
                throw URLError(.notConnectedToInternet)
            }
            return connection
        }
        changes = PlaylistSongAdds.Server(
            add: { try await connection().musicLibrary.add([$0.id], toPlaylist: playlistID) },
            takeOut: {
                try await PlaylistAdditions.takeOut($0.track, of: playlistID, library: connection().musicLibrary)
            },
            holds: {
                try await PlaylistAdditions.newestEntry(
                    of: $0.track, in: playlistID, library: connection().musicLibrary) != nil
            })
        similar = { seeds, excluding in
            let blendsThere =
                accounts.currentServerKind == .allstarr
                && accounts.currentCapabilities?.supports(.autoplaySeeds) == true
            return try await Self.songs(
                like: seeds, excluding: excluding, blendsThere: blendsThere, library: connection().musicLibrary)
        }
        songs = { start in
            let library = try connection().musicLibrary
            let first = try await library.playlistEntryPage(id: playlistID, startIndex: start, limit: 200)
            let rest = try await library.playlistEntryPages(
                id: playlistID, from: first.nextStartIndex, through: first.total, total: first.total)
            return ([first] + rest).flatMap { $0.entries.map(\.song.track) }
        }
        recent = {
            let connection = try connection()
            guard connection.capabilities.recentPlays else { return [] }
            let history = connection.jellyfin.flatMap {
                AllstarrHistory(connection: $0, capabilities: accounts.currentCapabilities)
            }
            return try await connection.musicLibrary.recentPlaysPage(history: history).plays.map(\.song)
        }
        favorites = { try await connection().musicLibrary.favoriteSongs(startIndex: 0, limit: 200).songs }
    }

    /// A server that takes several seeds blends them itself, as it does for Autoplay. Elsewhere it is one request a
    /// song, and one that fails leaves the others' answers.
    private static func songs(
        like seeds: [PlayableTrack], excluding: [String], blendsThere: Bool, library: any MusicLibraryClient
    ) async throws -> [PlayableTrack] {
        guard let first = seeds.first else { return [] }
        if blendsThere {
            return try await library.autoplayTracks(
                to: first.id, limit: similarSongs, seeds: seeds.dropFirst().map(\.id),
                exclude: Array(excluding.prefix(mostExcluded)))
        }
        let answers = await withTaskGroup(of: (Int, Result<[PlayableTrack], any Error>).self) { group in
            for (index, seed) in seeds.enumerated() {
                group.addTask {
                    do {
                        return (index, .success(try await library.similarTracks(to: seed.id, limit: similarSongs)))
                    } catch { return (index, .failure(error)) }
                }
            }
            var answers: [Int: Result<[PlayableTrack], any Error>] = [:]
            for await (index, answer) in group { answers[index] = answer }
            return seeds.indices.compactMap { answers[$0] }
        }
        let lists = answers.compactMap { try? $0.get() }
        if lists.isEmpty, case .failure(let error)? = answers.first { throw error }
        return PlaylistSuggestionPicks.blend(lists)
    }

    #if DEBUG
    /// For the fixtures, which have no server.
    init(
        changes: PlaylistSongAdds.Server, similar: @escaping PlaylistSuggestions.Source,
        recent: @escaping @MainActor () async throws -> [LibraryTrack],
        favorites: @escaping @MainActor () async throws -> [LibraryTrack]
    ) {
        self.changes = changes
        self.similar = similar
        songs = { _ in [] }
        self.recent = recent
        self.favorites = favorites
    }
    #endif
}

/// Adding songs to the playlist that is open, from its own page. The sheet of Add Songs and the suggestions under the
/// playlist's songs send through the same queue, so songs keep the order they were tapped in on both.
@MainActor
@Observable
final class PlaylistAdding {
    var showsSheet = false
    /// The listener may change the playlist, and its server can be reached.
    private(set) var isOffered = false
    private(set) var playlist: PlaylistSummary?
    private(set) var adds: PlaylistSongAdds?
    let suggestions = PlaylistSuggestions()
    /// The songs the playlist had when the sheet opened.
    private(set) var held = PlaylistSongSet()
    private(set) var isNearEnd = false
    /// Rises when the page's songs should be read again.
    private(set) var changes = 0

    @ObservationIgnored private(set) var service: PlaylistAddingService?
    @ObservationIgnored private var rows: [PlaylistDisplayRow] = []
    @ObservationIgnored private var isWhole = false
    /// The rows when the page last had all of them, to tell which songs it lost since.
    @ObservationIgnored private var wholeRows: [PlaylistDisplayRow] = []
    /// The farthest row that came on screen. The first rows do before the page has told how many there are.
    @ObservationIgnored private var farthestRow = -1
    @ObservationIgnored private var announcement: Task<Void, Never>?
    /// How far from its end the list starts looking for songs that go with it.
    private static let endDistance = 12

    func open(_ playlist: PlaylistSummary, service: PlaylistAddingService) {
        // The first rows may have come on screen before this.
        if self.service != nil { farthestRow = -1 }
        self.playlist = playlist
        self.service = service
        suggestions.clear()
        held = PlaylistSongSet()
        isNearEnd = false
        let adds = PlaylistSongAdds(server: service.changes)
        adds.finished = { [weak self] hasChanged, failed in
            if hasChanged { Self.announce(playlist.id, on: self) }
            let unseen = failed.filter { self?.isOnScreen($0) != true }
            guard !unseen.isEmpty else { return }
            PlaylistConfirmation.show(
                unseen.contains { adds.mark(for: $0) == .addFailed }
                    ? PlaylistMarks.failure(for: [self?.playlist ?? playlist]) ?? ""
                    : String(localized: "Your change couldn't be saved. Try again."))
        }
        self.adds = adds
    }

    func show(rows: [PlaylistDisplayRow], isWhole: Bool) {
        self.rows = rows
        self.isWhole = isWhole
        lookForEnd()
        guard isWhole else { return }
        forgetSongsTakenOut()
        wholeRows = rows
    }

    /// Songs added here and taken out on the page can be added again. While the sheet is open only the sheet changes
    /// the playlist, and rows read a moment ago may lack what it has added since.
    private func forgetSongsTakenOut() {
        guard !showsSheet, let adds, !adds.confirmed.isEmpty, !wholeRows.isEmpty else { return }
        let left = PlaylistSongSet(rows.map(\.entry.song.track))
        let gone = PlaylistSongSet(wholeRows.map(\.entry.song.track).filter { !left.holds($0) })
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
        guard !isNearEnd, isWhole, farthestRow >= 0, farthestRow >= rows.count - Self.endDistance else { return }
        isNearEnd = true
    }

    func loadSuggestions() async {
        guard let service else { return }
        await suggestions.load(for: rows.map(\.entry.song.track), from: service.similar)
        // The next row to come up asks again.
        if suggestions.hasError { isNearEnd = false }
    }

    func showOtherSuggestions() async {
        guard let service else { return }
        await suggestions.showOthers(for: rows.map(\.entry.song.track), from: service.similar)
        if suggestions.hasError {
            PlaylistConfirmation.show(String(localized: "Couldn't load results"))
        }
    }

    /// Which songs the playlist has: those on the page at once, then the rest of a long one.
    func readSongs() async {
        guard let service else { return }
        let shown = rows.map(\.entry.song.track)
        let isWhole = isWhole
        let known = await Task.detached(priority: .userInitiated) { PlaylistSongSet(shown) }.value
        guard !Task.isCancelled else { return }
        held = known
        guard !isWhole, let rest = try? await service.songs(shown.count), !Task.isCancelled else { return }
        held = await Task.detached(priority: .userInitiated) { PlaylistSongSet(shown + rest) }.value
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

    /// The page and the other lists read the playlist again once a run of quick taps is over, not after each of them.
    private static func announce(_ playlistID: String, on page: PlaylistAdding?) {
        PlaylistChanges.record(playlistID)
        page?.announcement?.cancel()
        let announcement = Task { [weak page] in
            guard (try? await Task.sleep(for: .milliseconds(700))) != nil else { return }
            PlaylistAdditions.announce(playlistID)
            page?.changes += 1
        }
        page?.announcement = announcement
    }
}

/// Keeps `PlaylistAdding` in step with the page, and presents its sheet.
struct PlaylistAddingHost: ViewModifier {
    let adding: PlaylistAdding
    let playlist: PlaylistSummary
    let rows: [PlaylistDisplayRow]
    let isWhole: Bool
    let isOffered: Bool
    /// The songs are being moved or saved; reading them again waits.
    let isBusy: Bool
    let reload: @MainActor @Sendable () async -> Void
    @Environment(AccountManager.self) private var accounts
    @State private var readChanges = 0

    func body(content: Content) -> some View {
        @Bindable var adding = adding
        content
            .onChange(
                of: PlaylistAddingTarget(playlistID: playlist.id, accountID: accounts.currentAccountId), initial: true
            ) { old, new in
                guard adding.service == nil || old != new else { return }
                adding.open(playlist, service: PlaylistAddingService(playlistID: playlist.id, accounts: accounts))
            }
            .onChange(of: playlist) { adding.rename(playlist) }
            .onChange(of: PlaylistAddingRows(rows: rows, isWhole: isWhole), initial: true) {
                adding.show(rows: rows, isWhole: isWhole)
            }
            .onChange(of: isOffered, initial: true) { adding.offer(isOffered) }
            // The sheet asks for the same songs while it is open.
            .task(id: adding.isNearEnd && isOffered && !adding.showsSheet) {
                guard adding.isNearEnd, isOffered, !adding.showsSheet else { return }
                await adding.loadSuggestions()
            }
            .task(id: PlaylistAddingReload(changes: adding.changes, isBusy: isBusy)) {
                guard adding.changes != readChanges, !isBusy else { return }
                let changes = adding.changes
                await reload()
                // Stopped halfway, as when the songs are being moved by now, it is still owed.
                if !Task.isCancelled { readChanges = changes }
            }
            .modifier(PlaylistSuggestionsMakingWay(adding: adding))
            .sheet(isPresented: $adding.showsSheet) {
                PlaylistAddSongsSheet(adding: adding).keepsPhoneLayout()
            }
    }

}

/// An added suggestion leaves its row to the next song, after its tick stood there for a moment.
struct PlaylistSuggestionsMakingWay: ViewModifier {
    let adding: PlaylistAdding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.onChange(of: adding.adds?.confirmed ?? []) { old, new in
            makeWay(for: new.filter { !old.contains($0) })
        }
    }

    private func makeWay(for songIDs: [String]) {
        guard !songIDs.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(reduceMotion ? nil : SongbirdMotion.list) {
                for id in songIDs where adding.adds?.mark(for: id) == .added { adding.suggestions.makeWay(id) }
            }
        }
    }
}

private struct PlaylistAddingTarget: Equatable {
    let playlistID: String
    let accountID: UUID?
}

private struct PlaylistAddingRows: Equatable {
    let rows: [PlaylistDisplayRow]
    let isWhole: Bool
}

private struct PlaylistAddingReload: Hashable {
    let changes: Int
    let isBusy: Bool
}
