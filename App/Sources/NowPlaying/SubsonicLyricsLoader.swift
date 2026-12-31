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
    var isDownloaded = false
    /// The song to look for on LRCLIB if the server has no timed lyrics; nil where LRCLIB isn't used.
    var lrclib: LrclibSong?
}

/// Keeps native lyrics and their saved copy scoped to the selected account and song.
@MainActor
@Observable
final class SubsonicLyricsLoader {
    private(set) var state = NowPlayingLyricsLoader.State.idle
    @ObservationIgnored private var request: SubsonicLyricsRequest?
    @ObservationIgnored private var completedRequest: SubsonicLyricsRequest?
    @ObservationIgnored private var generation = UUID()
    private let fetch: @MainActor (String, MusicAccountConnection) async throws -> Lyrics?
    private let retryDelay: @Sendable (Int) -> Duration
    private let isOnline: @Sendable () -> Bool
    private let lrclib: LrclibLyrics

    init(
        fetch: @escaping @MainActor (String, MusicAccountConnection) async throws -> Lyrics? = {
            let lyrics = try await $1.musicLibrary.lyrics(itemId: $0, allstarrRich: false)
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugWordTimings") {
                return lyrics?.withEstimatedWords
            }
            #endif
            return lyrics
        },
        retryDelay: @escaping @Sendable (Int) -> Duration = NowPlayingLyricsLoader.retryDelay,
        isOnline: @escaping @Sendable () -> Bool = { NetworkMonitor.shared.isConnected },
        lrclib: LrclibLyrics? = nil
    ) {
        self.fetch = fetch
        self.retryDelay = retryDelay
        self.isOnline = isOnline
        self.lrclib = lrclib ?? .shared
    }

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
        // Switched off, or the listener wants the server's for this song.
        let losesLrclib = self.request?.lrclib != nil && request.lrclib == nil && lyrics?.isFromLrclib == true
        self.request = request
        completedRequest = nil
        let generation = UUID()
        self.generation = generation
        defer {
            if self.generation == generation, !Task.isCancelled { completedRequest = request }
        }
        if changesSong || losesLrclib { state = .idle }
        guard request.isEnabled, let itemID = request.itemID, let accountID = request.source.accountID else {
            state = .idle
            return
        }
        state = lyrics.map { .showing($0, refreshing: true) } ?? .loading
        let key = "subsonic-lyrics:\(itemID)"
        if lyrics == nil, let cached = await saved(for: request, itemID: itemID, accountID: accountID, key: key) {
            guard self.generation == generation, !Task.isCancelled else { return }
            state = .showing(cached, refreshing: !request.isOffline && connection != nil)
        }
        guard self.generation == generation, !Task.isCancelled else { return }
        guard !request.isOffline, let connection, connection.subsonic != nil else {
            state = lyrics.map { .showing($0, refreshing: false) } ?? .waiting
            return
        }
        var tries = 0
        while true {
            do {
                let loaded = try await fetch(itemID, connection)
                try Task.checkCancellation()
                guard self.generation == generation else { return }
                let own = loaded.flatMap { $0.lines.isEmpty ? nil : $0 }
                if let song = request.lrclib {
                    await lrclib.complete(own, for: song, isDownloaded: request.isDownloaded) { best in
                        guard self.generation == generation else { return }
                        state = best.map { .showing($0, refreshing: false) } ?? .none
                    }
                } else {
                    // A download keeps lyrics its server never had: LRCLIB's, from before it was switched off.
                    let shown = own ?? (request.isDownloaded ? lyrics : nil)
                    state = shown.map { .showing($0, refreshing: false) } ?? .none
                    if request.isDownloaded, let own {
                        await DownloadedLyrics.keep(own, itemId: itemID, accountId: accountID)
                    }
                }
                if let own { try? await ResponseCache.shared.save(own, accountID: accountID, key: key) }
                return
            } catch {
                guard self.generation == generation, !Task.isCancelled else { return }
                // A server that didn't answer is asked again while the song plays, as the Jellyfin lyrics are;
                // one that refused gives the same answer every time.
                let isUnreachable = KeptLibraryWrites.isUnreachable(error)
                let failed: NowPlayingLyricsLoader.State = isUnreachable && !isOnline() ? .waiting : .failed
                // The dots stay through the first retry.
                if lyrics != nil || !isUnreachable || !isOnline() || tries > 0 {
                    state = lyrics.map { .showing($0, refreshing: false) } ?? failed
                }
                guard isUnreachable else { return }
                do { try await Task.sleep(for: retryDelay(tries)) } catch { return }
                guard self.generation == generation else { return }
                tries += 1
            }
        }
    }

    /// The copy on this device: the one last shown, the one kept with the song's download, or LRCLIB's.
    private func saved(
        for request: SubsonicLyricsRequest, itemID: String, accountID: UUID, key: String
    ) async -> Lyrics? {
        var own = await ResponseCache.shared.load(Lyrics.self, accountID: accountID, key: key)
        if own == nil, request.isDownloaded {
            own = await DownloadedLyrics.lyrics(itemId: itemID, accountId: accountID)
        }
        guard let song = request.lrclib else { return own }
        return await lrclib.bestKept(for: song, beside: own, isDownloaded: request.isDownloaded)
    }
}

#if DEBUG
extension Lyrics {
    /// `-SongbirdDebugWordTimings`: gives each timed line's words a share of its time by their length. A local demo
    /// server only knows when lines start, and pictures of the app should show the words lighting up one by one.
    fileprivate var withEstimatedWords: Lyrics {
        guard timing == .line else { return self }
        let timed: [LyricLine] = lines.indices.compactMap { index in
            var line = lines[index]
            let words = line.text.split(separator: " ")
            guard let start = line.start, !words.isEmpty else { return nil }
            let next = lines.indices.contains(index + 1) ? lines[index + 1].start : nil
            let end = max(line.end ?? next ?? start + 4, start + 0.5)
            let sung = (end - start) * 0.92
            let letters = Double(words.reduce(0) { $0 + $1.count + 2 })
            var time = start
            line.words = words.enumerated().map { index, word in
                let from = time
                time += sung * Double(word.count + 2) / letters
                return LyricWord(start: from, end: time, text: index == words.count - 1 ? String(word) : word + " ")
            }
            line.end = time
            return line
        }
        return Lyrics(timing: .word, lines: timed, sourceName: sourceName)
    }
}
#endif
