import DesignSystem
import Foundation
import Player
import ServerKit
import SongbirdModels
import SwiftUI

extension PlaylistAddingService {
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
        announce = { PlaylistAdditions.announce(playlistID) }
        say = { PlaylistConfirmation.show($0) }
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
}

/// Keeps `PlaylistAdding` in step with the page, and presents its sheet.
struct PlaylistAddingHost: ViewModifier {
    let adding: PlaylistAdding
    let playlist: PlaylistSummary
    let songs: PlaylistPageSongs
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
            .onChange(of: songs, initial: true) { adding.show(songs) }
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
            // A link can take the page away while its sheet is open.
            .onDisappear { adding.announce() }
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

private struct PlaylistAddingReload: Hashable {
    let changes: Int
    let isBusy: Bool
}
