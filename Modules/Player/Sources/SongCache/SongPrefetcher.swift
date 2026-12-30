import AVFAudio
import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels

/// Downloads the song after the playing one into the song cache, one song at a time, so a dead
/// zone between songs doesn't stop the music.
@MainActor
final class SongPrefetcher {
    /// What to download for one song, at the quality the resolver would pick for it now.
    struct Request: Sendable {
        let key: SongCacheKey
        let source: StreamSource
        let container: String?
        let policy: TransportSecurityPolicy
        /// The song's length, to reject a transcode that ended early.
        let duration: TimeInterval?
    }

    /// Downloads a request to a local file and returns it, or throws.
    typealias Fetch = @Sendable (Request) async throws -> URL
    /// Waits between attempts; tests pass a clock that doesn't sleep.
    typealias Wait = @Sendable (Duration) async throws -> Void

    /// The song being prefetched, or already handled, for the current next song.
    private(set) var itemId: String?

    /// All the server has of a song arrived, and it plays shorter than the library says. Another try would bring the
    /// same file.
    struct ShorterThanStated: Error {}

    private let cache: SongCache
    private let fetch: Fetch
    private let wait: Wait
    private let retryDelays: [Duration]
    /// The running download, which tests can await.
    private(set) var task: Task<Void, Never>?
    private var generation = 0

    init(
        cache: SongCache, fetch: @escaping Fetch = SongPrefetcher.download,
        wait: @escaping Wait = { try await Task.sleep(for: $0) },
        retryDelays: [Duration] = [.seconds(5), .seconds(20)]
    ) {
        self.cache = cache
        self.fetch = fetch
        self.wait = wait
        self.retryDelays = retryDelays
    }

    /// Follows the queue's next song. A different song stops the running download; a new one
    /// starts only once `playingIsLoaded`, because the playing song comes first.
    func update(
        next track: PlayableTrack?, playingIsLoaded: Bool,
        plan: @escaping @MainActor (PlayableTrack) async throws -> Request?
    ) {
        if track?.id != itemId { stop() }
        guard let track, playingIsLoaded, itemId == nil else { return }
        itemId = track.id
        generation += 1
        let generation = generation
        let cache = cache
        let fetch = fetch
        let wait = wait
        let delays = retryDelays
        task = Task { [weak self] in
            defer { if self?.generation == generation { self?.task = nil } }
            // Downloaded songs, songs already cached and songs without a server path are skipped.
            guard let request = try? await plan(track), !Task.isCancelled else { return }
            let isCached = await cache.contains(request.key)
            guard !isCached, !Task.isCancelled, (try? request.policy.validate(request.source.url)) != nil else {
                return
            }
            for attempt in 0...delays.count {
                do {
                    let file = try await fetch(request)
                    guard !Task.isCancelled else {
                        try? FileManager.default.removeItem(at: file)
                        return
                    }
                    await cache.insert(
                        file, for: request.key, container: request.container, prefetched: true, track: track)
                    return
                } catch {
                    guard !Task.isCancelled, attempt < delays.count, !(error is ShorterThanStated) else { return }
                    do { try await wait(delays[attempt]) } catch { return }
                }
            }
        }
    }

    /// Stops the running download for this song but remembers it, so it isn't started again.
    /// The player then streams the song itself instead of waiting for the download.
    func yield(_ itemId: String) {
        guard self.itemId == itemId, let task else { return }
        task.cancel()
        self.task = nil
    }

    /// Stops any download and forgets the song.
    func stop() {
        task?.cancel()
        task = nil
        itemId = nil
    }

    /// Downloads with the account's transport rules on every redirect and the final address.
    nonisolated static let download: Fetch = { request in
        let url = request.source.url
        try request.policy.validate(url)
        var urlRequest = URLRequest(url: url)
        for (field, value) in request.source.headers { urlRequest.setValue(value, forHTTPHeaderField: field) }
        let delegate = TransportSecurityRedirectDelegate(policy: request.policy)
        let (downloaded, response) = try await URLSession.shared.download(for: urlRequest, delegate: delegate)
        // The container's extension lets Core Audio identify the file when checking a transcode.
        let file = FileManager.default.temporaryDirectory
            .appending(path: "prefetch-\(UUID().uuidString)").appendingPathExtension(request.container ?? "audio")
        do {
            try FileManager.default.moveItem(at: downloaded, to: file)
        } catch {
            try? FileManager.default.removeItem(at: downloaded)
            throw error
        }
        do {
            try delegate.validateRedirects()
            guard let finalURL = response.url else { throw URLError(.badURL) }
            try request.policy.validate(finalURL)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let bytes = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            guard bytes > 0, http.expectedContentLength <= 0 || bytes == http.expectedContentLength else {
                throw URLError(.networkConnectionLost)
            }
            // Whatever the server said about its length, the file must play as the whole song.
            if !isComplete(file, container: request.container, duration: request.duration) {
                if http.expectedContentLength > 0 { throw ShorterThanStated() }
                throw URLError(.networkConnectionLost)
            }
            AllstarrPlaybackRequests.note(http)
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    /// Whether a file plays as the whole song: a server can end a stream early without saying so,
    /// and a FLAC written while streaming declares no length at all, so the file itself is measured.
    nonisolated static func isComplete(_ file: URL, container: String?, duration: TimeInterval?) -> Bool {
        AudioFileCheck.holdsWholeSong(file, container: container, duration: duration)
    }
}

extension StreamSource {
    var url: URL {
        switch self {
        case .file(let url, _, _), .transcode(let url, _, _): url
        }
    }

    var headers: [String: String] {
        switch self {
        case .file(_, let headers, _), .transcode(_, let headers, _): headers
        }
    }

    var container: String? {
        switch self {
        case .file(_, _, let container): container
        case .transcode(_, _, let container): container
        }
    }

    var isLocalFile: Bool { url.isFileURL }

    var isTranscode: Bool {
        if case .transcode = self { true } else { false }
    }
}
