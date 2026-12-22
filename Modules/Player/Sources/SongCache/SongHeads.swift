import Foundation
import PlaybackEngine
import SongbirdModels
import Synchronization

/// The first seconds of the next two songs, kept in memory so a skip to either, or a second skip right after the
/// first, starts at once instead of after a new request has crossed the distance to the server (far from
/// the server, a song that wasn't on the phone took 1.65–2.1 s to sound). Only for songs
/// that stream as their original file, at the quality they'd stream at now; never for a downloaded or cached song, nor
/// offline, on a weak line or in low data mode (`PlayerStreamResolver.prefetchRequest` says which).
///
/// A song that plays uses its head's bytes, so only the heads of songs skipped over, and the start of the next song
/// when the whole-song prefetch fetches it again, are extra data.
@MainActor
final class SongHeads {
    typealias Fetch = @Sendable (SongPrefetcher.Request, Int) async throws -> StreamHead
    typealias Wait = @Sendable (Duration) async throws -> Void

    /// How long the upcoming songs must stay the same before their heads are fetched: a run of skips doesn't fetch
    /// one for every song it passes, and the song that just started has the line to itself for its own start.
    static let settle: Duration = .seconds(1)

    /// `-SongbirdDebugNoHeads` fetches none, so one build can be timed with and without them.
    static let areOn: Bool = {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugNoHeads")
        #else
        true
        #endif
    }()

    private let cache: SongCache
    private let fetch: Fetch
    private let wait: Wait
    /// The heads in memory, which a song's stream takes as it opens.
    let store = SongHeadStore()
    /// The upcoming songs, in order, whose heads are fetched.
    private var wanted: [String] = []
    /// Songs whose heads are kept: the upcoming ones and the one starting, until it takes its head.
    private var kept: Set<String> = []
    /// The fetch running for each song. A song that stays upcoming keeps its fetch when the list around it changes:
    /// a skip used to cancel a head 0.4 s from done for the song that had just become next (simulator).
    private var fetches: [String: Task<Void, Never>] = [:]
    /// The loop that fetches the upcoming songs' heads one at a time, which tests can await.
    private(set) var task: Task<Void, Never>?

    init(
        cache: SongCache, fetch: @escaping Fetch = SongHeads.download,
        wait: @escaping Wait = { try await Task.sleep(for: $0) }
    ) {
        self.cache = cache
        self.fetch = fetch
        self.wait = wait
    }

    /// Follows the songs after the playing one. A head for a song that is no longer upcoming or playing goes, and so
    /// does a fetch for a song no longer upcoming: the one starting streams from the server anyway.
    func update(
        upcoming tracks: [PlayableTrack], playing: String?,
        plan: @escaping @MainActor (PlayableTrack) async throws -> SongPrefetcher.Request?
    ) {
        let ids = tracks.map(\.id)
        kept = Set(ids + [playing].compactMap { $0 })
        store.keep(kept)
        for (id, fetch) in fetches where !ids.contains(id) {
            fetch.cancel()
            fetches[id] = nil
        }
        guard ids != wanted else { return }
        wanted = ids
        task?.cancel()
        task = nil
        guard !tracks.isEmpty, Self.areOn else { return }
        let wait = wait
        task = Task { [weak self] in
            do { try await wait(Self.settle) } catch { return }
            for track in tracks {
                guard !Task.isCancelled, let self, self.wanted.contains(track.id) else { return }
                if self.store.holds(track.id) { continue }
                let fetch = self.fetches[track.id] ?? self.startFetch(track, plan: plan)
                self.fetches[track.id] = fetch
                await fetch.value
                if self.fetches[track.id] == fetch { self.fetches[track.id] = nil }
            }
        }
    }

    // A task of its own, so it outlives the loop that started it while its song stays upcoming.
    private func startFetch(
        _ track: PlayableTrack, plan: @escaping @MainActor (PlayableTrack) async throws -> SongPrefetcher.Request?
    ) -> Task<Void, Never> {
        let cache = cache
        let fetch = fetch
        return Task { [weak self] in
            guard let request = try? await plan(track), !Task.isCancelled,
                case .file(let url, _, _) = request.source, !url.isFileURL,
                await !cache.contains(request.key), !Task.isCancelled,
                let head = try? await fetch(request, Self.byteCount(for: track)),
                !Task.isCancelled, let self, self.kept.contains(track.id)
            else { return }
            self.store.put(head, for: request.key)
        }
    }

    /// Drops a song's head, and any fetch of one, once another recording plays under its id: its first seconds
    /// would come before the rest of the new one.
    func discard(_ itemId: String) {
        fetches.removeValue(forKey: itemId)?.cancel()
        store.drop(itemId)
    }

    /// Heads kept now, for tests.
    var keys: Set<SongCacheKey> { store.keys }

    /// Enough for the file's tags and embedded cover, which in a FLAC can take a few hundred kilobytes before the
    /// first sound, and about six seconds of sound: time for the rest of the file to start arriving.
    nonisolated static func byteCount(for track: PlayableTrack) -> Int {
        guard let bitrate = track.bitrate, bitrate > 0 else { return 1_048_576 }
        return min(1_572_864, max(393_216, 262_144 + bitrate / 8 * 6))
    }

    /// Fetches on the session songs stream on, with the account's transport rules.
    nonisolated static let download: Fetch = { request, count in
        let policy = request.policy
        return try await StreamHeads.fetch(url: request.source.url, headers: request.source.headers, count: count) {
            try policy.validate($0)
        }
    }
}

/// The heads in memory. A song's stream takes its head as it opens, on its decoding thread, so a head that arrives
/// after the player prepared the song still counts: the engine prepares the next song early, and one head finished
/// 0.4 s before its skip but after that (simulator). Only one stream gets a head; one opened again, as
/// after a failure, starts without it.
final class SongHeadStore: Sendable {
    private let heads = Mutex<[SongCacheKey: StreamHead]>([:])

    func take(_ key: SongCacheKey) -> StreamHead? {
        heads.withLock { $0.removeValue(forKey: key) }
    }

    func put(_ head: StreamHead, for key: SongCacheKey) {
        heads.withLock { $0[key] = head }
    }

    /// Drops the heads of every song not in `itemIds`.
    func keep(_ itemIds: Set<String>) {
        heads.withLock { heads in heads = heads.filter { itemIds.contains($0.key.itemId) } }
    }

    func drop(_ itemId: String) {
        heads.withLock { heads in heads = heads.filter { $0.key.itemId != itemId } }
    }

    func holds(_ itemId: String) -> Bool {
        heads.withLock { $0.keys.contains { $0.itemId == itemId } }
    }

    var keys: Set<SongCacheKey> { heads.withLock { Set($0.keys) } }
}
