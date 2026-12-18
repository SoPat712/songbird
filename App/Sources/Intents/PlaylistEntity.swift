import AppIntents
import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels

struct PlaylistEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static let defaultQuery = PlaylistEntityQuery()

    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(id: String, name: String, accountID: UUID) {
        self.id = "\(accountID.uuidString):\(id)"
        self.name = name
    }

    var serverID: String { String(id.split(separator: ":", maxSplits: 1).last ?? "") }

    func belongs(to accountID: UUID) -> Bool { id.hasPrefix("\(accountID.uuidString):") }
}

struct PlaylistEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
        let entities = try await availablePlaylists(includingHidden: true)
        return identifiers.compactMap { id in entities.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [PlaylistEntity] {
        try await availablePlaylists(includingHidden: true).filter { $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [PlaylistEntity] { try await availablePlaylists(includingHidden: false) }

    /// The playlists Library shows; asked by name, hidden ones too.
    @MainActor
    private func availablePlaylists(includingHidden: Bool) async throws -> [PlaylistEntity] {
        let runtime = SongbirdIntentRuntime.shared
        let (accounts, _) = try await runtime.ready()
        guard let accountID = accounts.currentAccountId else { return [] }
        let cached = await Task.detached { () -> WidgetSnapshot? in
            guard
                let container = FileManager.default.containerURL(
                    forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID),
                let data = try? Data(contentsOf: container.appendingPathComponent(WidgetSnapshot.snapshotFileName))
            else { return nil }
            return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
        }.value
        var entities: [PlaylistEntity] = []
        if cached?.accountID == accountID {
            let hidden = includingHidden ? Set<String>() : accounts.hiddenPlaylists.ids(for: accountID)
            let items = (cached?.pinnedPlaylists ?? []) + (cached?.recentlyPlayed ?? []).filter { $0.kind == .playlist }
            var seen: Set<String> = []
            entities = items.filter { !hidden.contains($0.id) && seen.insert($0.id).inserted }.map {
                PlaylistEntity(id: $0.id, name: $0.title, accountID: accountID)
            }
        }
        if let connection = accounts.currentMusicConnection {
            do {
                let loaded = try await connection.musicLibrary.libraryPlaylists()
                let playlists = includingHidden ? loaded.findable : loaded.shown.map(\.summary)
                guard runtime.isCurrent(accountID, connection: connection) else {
                    throw PlaybackIntentError.changedAccount
                }
                entities = PlaylistSuggestions.ordered(playlists, cachedIDs: entities.map(\.serverID)).map {
                    PlaylistEntity(id: $0.id, name: $0.name, accountID: accountID)
                }
            } catch {
                guard accounts.currentAccountId == accountID else { throw PlaybackIntentError.changedAccount }
                if entities.isEmpty { throw error }
            }
        }
        guard accounts.currentAccountId == accountID else { throw PlaybackIntentError.changedAccount }
        return entities
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play a playlist in Songbird"
    static let description = IntentDescription("Play a playlist from your current music server.")
    @Parameter(title: "Playlist") var playlist: PlaylistEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$playlist)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let runtime = SongbirdIntentRuntime.shared
        let (accountID, connection) = try await runtime.connection()
        guard playlist.belongs(to: accountID) else { throw PlaybackIntentError.missingPlaylist }
        let (accounts, player) = try await runtime.ready()
        guard runtime.isCurrent(accountID, connection: connection) else { throw PlaybackIntentError.changedAccount }
        let requestToken = player.beginPlaybackRequest()
        let library = connection.musicLibrary
        let detail = try await library.playlist(id: playlist.serverID, entryLimit: 200)
        try Task.checkCancellation()
        guard runtime.isCurrent(accountID, connection: connection) else { throw PlaybackIntentError.changedAccount }
        guard !detail.entries.isEmpty else { throw PlaybackIntentError.empty }
        let context = QueueContext(kind: .playlist, id: detail.summary.id, title: detail.summary.name)
        player.play(detail.entries.map(\.song.track), context: context, requestToken: requestToken)
        runtime.playbackCoordinator.continueLoading(
            library: library, playlistID: detail.summary.id, offset: detail.entries.count,
            total: detail.summary.songCount, seen: Set(detail.entries.map(\.id)),
            context: context, accounts: accounts, player: player, requestToken: requestToken, onFailure: {}
        )
        await runtime.publish()
        return .result()
    }
}
