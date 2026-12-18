import Foundation
import LyricsKit
import Observation
import ServerKit

struct SubsonicLyricsRequest: Hashable, Sendable {
    let itemID: String?
    let source: LibrarySourceID
    let isEnabled: Bool
    let isOffline: Bool
    let networkRevision: Int
}

/// Keeps native lyrics and their saved copy scoped to the selected account and song.
@MainActor
@Observable
final class SubsonicLyricsLoader {
    private(set) var state = NowPlayingLyricsLoader.State.idle
    @ObservationIgnored private var request: SubsonicLyricsRequest?
    @ObservationIgnored private var completedRequest: SubsonicLyricsRequest?
    @ObservationIgnored private var generation = UUID()

    var lyrics: Lyrics? {
        if case .showing(let lyrics, _) = state { lyrics } else { nil }
    }

    /// Whether the loader has caught up with this song; until it has, its lyrics are still the last song's.
    func follows(_ itemID: String?) -> Bool { request?.itemID == itemID }

    var isLoading: Bool {
        switch state {
        case .loading: true
        case .showing(_, let refreshing): refreshing
        default: false
        }
    }

    func load(_ request: SubsonicLyricsRequest, connection: MusicAccountConnection?) async {
        guard self.request != request || completedRequest != request else { return }
        let changesSong =
            self.request?.itemID != request.itemID
            || self.request?.source.accountID != request.source.accountID
        self.request = request
        completedRequest = nil
        let generation = UUID()
        self.generation = generation
        defer {
            if self.generation == generation, !Task.isCancelled { completedRequest = request }
        }
        if changesSong { state = .idle }
        guard request.isEnabled, let itemID = request.itemID, let accountID = request.source.accountID else {
            state = .idle
            return
        }
        state = lyrics.map { .showing($0, refreshing: true) } ?? .loading
        let key = "subsonic-lyrics:\(itemID)"
        if lyrics == nil, let cached = await ResponseCache.shared.load(Lyrics.self, accountID: accountID, key: key) {
            guard self.generation == generation, !Task.isCancelled else { return }
            state = .showing(cached, refreshing: !request.isOffline && connection != nil)
        }
        guard self.generation == generation, !Task.isCancelled else { return }
        guard !request.isOffline, let connection, connection.subsonic != nil else {
            state = lyrics.map { .showing($0, refreshing: false) } ?? .waiting
            return
        }
        do {
            let loaded = try await connection.musicLibrary.lyrics(itemId: itemID, allstarrRich: false)
            try Task.checkCancellation()
            guard self.generation == generation else { return }
            if let loaded, !loaded.lines.isEmpty {
                state = .showing(loaded, refreshing: false)
                try? await ResponseCache.shared.save(loaded, accountID: accountID, key: key)
            } else {
                state = .none
            }
        } catch {
            guard self.generation == generation, !Task.isCancelled else { return }
            state = lyrics.map { .showing($0, refreshing: false) } ?? .failed
        }
    }
}
