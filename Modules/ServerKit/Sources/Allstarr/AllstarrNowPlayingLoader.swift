import AllstarrAPI
import Foundation
import LyricsKit
import OSLog
import PlaybackEngine
import SongbirdModels

/// Shares one batch between the playing song's independent loaders, and a second between the songs after it.
@MainActor
public final class AllstarrNowPlayingLoader {
    /// The active account's coordinator, shared by facts and lyrics.
    public static let shared = AllstarrNowPlayingLoader()

    private struct Scope: Equatable {
        let source: ItemFactsConnectionID
        let authorization: String
        let securityPolicy: TransportSecurityPolicy
    }

    private struct Job {
        let id: UUID
        let itemId: String
        let occurrenceId: UUID?
        let ids: Set<String>
        let started: ContinuousClock.Instant
        /// The playing song's own batch.
        let task: Task<NowPlayingBatchResult?, Never>
        /// The upcoming songs' batch, sent once the playing song's has answered.
        let upcoming: Task<NowPlayingBatchResult?, Never>?
    }

    private var scope: Scope?
    private var job: Job?
    private var invalidated: Set<String> = []
    private var completed = false
    private var parts: [String: AllstarrBatchResponse.Part] = [:]

    /// Creates an isolated batch coordinator, primarily for request tests.
    public init() {}

    /// Captures the current occurrence and the next two entries without advancing or reshuffling the queue.
    public func prepare(
        queue: PlayQueue, accountId: UUID?, connection: JellyfinConnection?, capabilities: AllstarrCapabilities?,
        isOffline: Bool, session: URLSession = .api
    ) {
        let next =
            queue.repeatMode == .one
            ? []
            : [queue.playingNext, queue.continuePlaying, queue.autoplay].lazy.joined().prefix(2).map(\.track)
        prepare(
            track: queue.current?.track, next: next, occurrenceId: queue.current?.id,
            accountId: accountId, connection: connection, capabilities: capabilities, isOffline: isOffline,
            session: session
        )
    }

    /// Starts before facts, visible lyrics and queue prefetching ask for the song.
    /// Older servers and offline playback keep their existing loading paths.
    public func prepare(
        track: PlayableTrack?, next: [PlayableTrack], occurrenceId: UUID? = nil,
        accountId: UUID?, connection: JellyfinConnection?, capabilities: AllstarrCapabilities?,
        isOffline: Bool, session: URLSession = .api
    ) {
        guard let track, !track.id.isEmpty, let connection, connection.isAllstarr, !isOffline,
            capabilities?.supports(.tracks) == true, capabilities?.supports(.batch) == true
        else {
            clear()
            return
        }
        let source = Scope(
            source: ItemFactsConnectionID(accountId: accountId, connection: connection, capabilities: capabilities),
            authorization: connection.authorization, securityPolicy: connection.securityPolicy
        )
        if scope != source {
            clear()
            scope = source
        }
        if let job, job.itemId == track.id, job.occurrenceId == occurrenceId { return }
        job?.task.cancel()
        job?.upcoming?.cancel()
        invalidated = []
        completed = false
        var ids = Set([track.id])
        let upcoming = next.filter { ids.insert($0.id).inserted }.prefix(2)
        let requests = ([track.id] + upcoming.map(\.id)).enumerated().compactMap { index, id in
            Self.request(id: id, index: index)
        }
        let previous = parts
        let service = AllstarrService(connection: connection, capabilities: capabilities)
        let jobId = UUID()
        // The playing song goes alone and first. A batch answers when its slowest part is ready, and with the two
        // upcoming songs beside it Now Playing waited for all three songs' lyrics before it had its own: 287–407 ms
        // for three library songs and 662–796 ms with a streamed one among them, measured on a real
        // library. The upcoming songs are only read ahead, so theirs follows once the first has answered.
        let playing = Array(requests.prefix(1))
        let later = Array(requests.dropFirst())
        let task = Task { [weak self] in
            let result = try? await service.nowPlayingBatch(playing, previous: previous, session: session)
            guard !Task.isCancelled, let self, self.job?.id == jobId else { return nil as NowPlayingBatchResult? }
            self.completed = true
            self.keep(result, of: playing, accountId: accountId, connection: connection)
            return result
        }
        let upcomingTask: Task<NowPlayingBatchResult?, Never>? =
            later.isEmpty
            ? nil
            : Task { [weak self] in
                // A server that refused the first batch isn't asked a second time: each loader falls back by itself.
                guard await task.value != nil, !Task.isCancelled, let self, self.job?.id == jobId else {
                    return nil as NowPlayingBatchResult?
                }
                let result = try? await service.nowPlayingBatch(later, previous: self.parts, session: session)
                guard !Task.isCancelled, self.job?.id == jobId else { return nil as NowPlayingBatchResult? }
                self.keep(result, of: later, accountId: accountId, connection: connection)
                return result
            }
        job = Job(
            id: jobId, itemId: track.id, occurrenceId: occurrenceId,
            ids: Set(requests.map(\.itemId)), started: .now, task: task, upcoming: upcomingTask
        )
    }

    /// Keeps a batch's parts for the next conditional read and hands its lyrics to the prefetcher.
    private func keep(
        _ result: NowPlayingBatchResult?, of requests: [NowPlayingBatchRequest], accountId: UUID?,
        connection: JellyfinConnection
    ) {
        guard let result else { return }
        if invalidated.isEmpty {
            // Only what this batch asked for: the other batch's parts are its own to write.
            for request in requests { parts[request.request.path] = result.parts[request.request.path] }
        } else {
            parts = [:]
        }
        LyricsPrefetcher.rememberBatch(
            result.snapshots.filter { !invalidated.contains($0.key) }, accountId: accountId, connection: connection
        )
    }

    func snapshot(for itemId: String, connection: JellyfinConnection) async -> NowPlayingBatchSnapshot? {
        guard let job, job.ids.contains(itemId), !invalidated.contains(itemId),
            job.started.duration(to: .now) < .seconds(600), matches(connection)
        else { return nil }
        // The playing song's answer comes from its own batch; an upcoming song's from the one behind it.
        let result = itemId == job.itemId ? await job.task.value : await job.upcoming?.value
        guard !Task.isCancelled, self.job?.id == job.id, !invalidated.contains(itemId), matches(connection) else {
            return nil
        }
        return result?.snapshots[itemId]
    }

    func invalidate(_ ids: [String]?, accountId: UUID? = nil, connection: JellyfinConnection) {
        guard scope?.source.accountId == accountId, matches(connection), let job else { return }
        if let ids {
            invalidated.formUnion(ids)
        } else {
            // A reconnect leaves reads already on their way alone, like the existing lyrics cache.
            guard completed else { return }
            invalidated.formUnion(job.ids)
        }
        // The batch contract has no conditional request field; retain ETags only while their bodies are valid.
        parts = [:]
    }

    func reset(accountId: UUID?, connection: JellyfinConnection?) {
        guard let connection, scope?.source.accountId == accountId, matches(connection) else { return }
        clear()
    }

    private func matches(_ connection: JellyfinConnection) -> Bool {
        scope?.source.address == connection.baseURL && scope?.source.userId == connection.userId
            && scope?.source.deviceId == connection.deviceId
            && scope?.source.credentialGeneration == connection.credentialGeneration
            && scope?.authorization == connection.authorization && scope?.securityPolicy == connection.securityPolicy
            && connection.isAllstarr
    }

    private func clear() {
        job?.task.cancel()
        job?.upcoming?.cancel()
        job = nil
        scope = nil
        parts = [:]
        invalidated = []
        completed = false
    }

    private static func request(id: String, index: Int) -> NowPlayingBatchRequest? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        // The live contract spells the source view lyricsSources and exposes lyrics views only on single tracks.
        // Facts only: the stream link comes from the player's own playback resolve, since reading playback here
        // opened the audio source inside a track read (Allstarr).
        let views = index == 0 ? "lyrics,lyricsSources,match" : "lyrics"
        return NowPlayingBatchRequest(
            itemId: id,
            request: AllstarrBatchRequest(
                id: "track-\(index)", path: "/allstarr/v1/tracks/\(encoded)?include=album&views=\(views)"
            )
        )
    }
}

struct NowPlayingBatchRequest: Sendable {
    let itemId: String
    let request: AllstarrBatchRequest
}

struct NowPlayingBatchResult: Sendable {
    let snapshots: [String: NowPlayingBatchSnapshot]
    let parts: [String: AllstarrBatchResponse.Part]
}

struct NowPlayingBatchSnapshot: Sendable {
    let facts: ItemFacts?
    let lyrics: Lyrics?
    let hasLyrics: Bool
    let sources: AllstarrLyricsSources?
    let match: AllstarrMatch?
    let autoplay: [PlayableTrack]?
    let autoplayHasMore: Bool
}

extension AllstarrService {
    func nowPlayingBatch(
        _ requests: [NowPlayingBatchRequest], previous: [String: AllstarrBatchResponse.Part], session: URLSession
    ) async throws -> NowPlayingBatchResult? {
        guard let response = try await batch(requests.map(\.request), session: session) else { return nil }
        var snapshots: [String: NowPlayingBatchSnapshot] = [:]
        var parts = previous
        for item in requests {
            guard let received = response.responses[item.request.id] else { continue }
            let part: AllstarrBatchResponse.Part
            if received.status == 304, let cached = previous[item.request.path], cached.etag != nil {
                part = cached
            } else {
                part = received
            }
            guard part.status == 200 else { continue }
            let body = part.body
            let identity = try? body["track"]?.decode(BatchTrackIdentity.self)
            // A response for a different spelling is usable only if it actually aliases the requested song.
            guard let identity, identity.id == item.itemId || identity.aliases.contains(item.itemId) else {
                parts[item.request.path] = nil
                continue
            }
            parts[item.request.path] = part
            let track = try? body["track"]?.decode(BatchTrack.self)
            let views = body["views"]
            let statuses = (try? body["viewStatus"]?.decode([String: String].self)) ?? [:]
            func view<Value: Decodable>(_ name: String, _ type: Value.Type) -> Value? {
                guard statuses[name] == nil || statuses[name] == "ok" else { return nil }
                return try? views?[name]?.decode(type)
            }
            let rich = view("lyrics", Components.Schemas.RichLyrics.self)
            let sources = view("lyricsSources", Components.Schemas.ClientLyricsSources.self)
            let match = view("match", Components.Schemas.ClientItemMatch.self)
            let autoplay = view("autoplay", BatchAutoplay.self)
            snapshots[item.itemId] = NowPlayingBatchSnapshot(
                facts: track?.facts(id: item.itemId, connection: connection),
                lyrics: rich.flatMap(richLyrics), hasLyrics: rich != nil,
                sources: sources.map(lyricsSources), match: match.map(matchFacts),
                autoplay: autoplay.flatMap { page in
                    guard !page.tracks.isEmpty || page.next == nil else { return nil }
                    var seen: Set<String> = [item.itemId]
                    return page.tracks.compactMap { track in
                        guard track.id != identity.id, !track.aliases.contains(item.itemId) else { return nil }
                        let playable = track.playable(connection: connection)
                        return seen.insert(playable.id).inserted ? playable : nil
                    }
                }, autoplayHasMore: autoplay?.next != nil
            )
        }
        // Keep a bounded set of path-specific bodies; correlation ids are reused on every song change.
        if parts.count > 32 { parts = parts.filter { path, _ in requests.contains { $0.request.path == path } } }
        return NowPlayingBatchResult(snapshots: snapshots, parts: parts)
    }
}

private let autoplayPageLogger = AppLog("autoplay")

// Autoplay generations have their own resource and never share the reusable facts/lyrics batch.
extension JellyfinLibrary {
    /// `seeds` and `exclude` go with every page of one cursor, as the server's order depends on them; the server allows
    /// 3 seeds and 200 exclusions.
    ///
    /// For a song nobody has used yet the server answers before its services have: an empty page with a cursor means
    /// "ask again", and the cursor stays the same until there are songs. So an empty page is asked once more after
    /// `pause`, for `patience` in all; the server gives a radio 8 s.
    func freshAllstarrAutoplay(
        to itemId: String, limit: Int, seeds: [String] = [], exclude: [String] = [], session: URLSession = .api,
        pause: Duration = .seconds(1), patience: Duration = .seconds(12)
    ) async throws -> [PlayableTrack] {
        guard limit > 0 else { return [] }
        let started = ContinuousClock.now
        var tracks: [PlayableTrack] = []
        var seen: Set<String> = [itemId]
        var cursor: String?
        var visited: Set<String> = []
        let decoder = JSONDecoder()
        // allstarr's tracks include ISO-8601 lastPlayedAt strings for previously played recommendations.
        // Match the batch decoder; JSONDecoder's default numeric dates reject the entire page.
        decoder.dateDecodingStrategy = .custom { decoder in
            try ServerDateTranscoder().decode(decoder.singleValueContainer().decode(String.self))
        }
        // Bound the pages with songs and reject cursors that loop among them.
        var pages = 0
        while pages < 4 {
            var query = [URLQueryItem(name: "limit", value: String(min(50, limit - tracks.count)))]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            query += seeds.filter { !$0.isEmpty && $0 != itemId }.prefix(3).map {
                URLQueryItem(name: "seed", value: $0)
            }
            query += exclude.filter { !$0.isEmpty }.prefix(200).map { URLQueryItem(name: "exclude", value: $0) }
            let url = try connection.url(path: ["allstarr", "v1", "tracks", itemId, "autoplay"], query: query)
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            try Task.checkCancellation()
            let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse else { throw AllstarrServiceError.unavailable }
            guard response.statusCode == 200 else {
                throw AllstarrServiceError.response(status: response.statusCode, data: data)
            }
            let page = try decoder.decode(BatchAutoplay.self, from: data)
            if let failure = page.failures.first {
                autoplayPageLogger.notice(
                    "autoplay page left out \(page.failures.count) of \(page.failures.count + page.tracks.count) songs: \(failure)"
                )
            }
            if page.tracks.isEmpty, page.failures.isEmpty {
                // Songs found so far don't wait for more.
                guard tracks.isEmpty, let next = page.next, started.duration(to: .now) + pause < patience else { break }
                cursor = next
                try await Task.sleep(for: pause)
                continue
            }
            pages += 1
            tracks += page.tracks.compactMap { track in
                guard !track.aliases.contains(itemId), seen.insert(track.id).inserted else { return nil }
                return track.playable(connection: connection)
            }
            guard tracks.count < limit, let next = page.next, visited.insert(next).inserted else { break }
            cursor = next
        }
        return Array(tracks.prefix(limit))
    }
}

/// One song the client can't read is left out rather than losing the whole page: a page that failed to decode
/// was taken for no answer, and Autoplay ran out while the server had sent two dozen songs.
private struct BatchAutoplay: Decodable {
    let tracks: [BatchTrack]
    let failures: [String]
    let next: String?

    private enum CodingKeys: String, CodingKey { case tracks, next }

    private struct Entry: Decodable {
        let result: Result<BatchTrack, any Error>

        init(from decoder: any Decoder) throws {
            do {
                result = .success(try BatchTrack(from: decoder))
            } catch {
                result = .failure(error)
            }
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try container.decode([Entry].self, forKey: .tracks)
        var tracks: [BatchTrack] = []
        var failures: [String] = []
        for entry in entries {
            switch entry.result {
            case .success(let track): tracks.append(track)
            case .failure(let error): failures.append(Self.describe(error))
            }
        }
        self.tracks = tracks
        self.failures = failures
        next = try container.decodeIfPresent(String.self, forKey: .next)
    }

    /// Where in the song the reading failed, without its values.
    private static func describe(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return String(describing: type(of: error)) }
        func path(_ context: DecodingError.Context) -> String {
            context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        }
        switch error {
        case .keyNotFound(let key, let context): return "missing \(path(context)).\(key.stringValue)"
        case .valueNotFound(_, let context): return "null at \(path(context))"
        case .typeMismatch(let type, let context): return "not \(type) at \(path(context))"
        case .dataCorrupted(let context): return "unreadable at \(path(context))"
        @unknown default: return "unreadable"
        }
    }
}

private struct BatchTrackIdentity: Decodable {
    let id: String
    let aliases: [String]
}

/// A track as allstarr writes it, shared by every read that returns songs.
struct BatchTrack: Decodable {
    /// `libraryId` is the media server's own id, sent when the artist or album is in the library.
    /// The browse pages open by that id; allstarr's reference id (`art_…`, `alb_…`) is refused there.
    /// One that is only on a service carries its older id (`ext-<provider>-artist-…`) in `aliases` instead, which
    /// the same pages open, as they do from search. A credit made from a name alone has neither.
    struct Ref: Decodable {
        let id: String?
        let name: String
        let libraryId: String?
        let aliases: [String]?

        /// The id the artist and album pages can open, or the reference's own when there is no other.
        var pageID: String? { libraryId ?? aliases?.first ?? id }
    }
    struct Artwork: Decodable { let url: String }
    struct Provider: Decodable {
        let id: String
        let name: String
        let iconUrl: String?
        let glyphUrl: String?
    }
    struct Format: Decodable {
        let container: String?
        let codec: String?
        let bitrate: Int?
        let sampleRate: Int?
        let bitDepth: Int?
    }
    struct Keep: Decodable {
        let state: String
        let progress: Double?
    }
    struct Match: Decodable {
        let state: String
        let confidence: Double?
        let authority: String
    }
    struct Availability: Decodable {
        let available: Bool
        let format: String?
        let source: String?
    }

    let id: String
    let aliases: [String]
    let libraryItemId: String?
    let canonicalRecordingId: String?
    let onlyAtProvider: AllstarrFlag?
    let isExternal: Bool
    let provider: Provider?
    let externalIds: [String: String]
    let title: String
    let artists: [Ref]
    let album: Ref?
    let disc: Int?
    let track: Int?
    let durationMs: Int64?
    let artwork: Artwork?
    let format: Format?
    let trackGainDb: Float?
    let albumGainDb: Float?
    let explicit: Bool?
    let saved: Bool
    let playCount: Int?
    let lastPlayedAt: Date?
    let keep: Keep
    let match: Match?
    let lyrics: Availability

    func facts(id: String, connection: JellyfinConnection) -> ItemFacts {
        var facts = ItemFacts(
            id: id, isExternal: isExternal, canonicalRecordingId: canonicalRecordingId, isrc: externalIds["isrc"],
            provider: provider.map {
                AllstarrProvider(
                    id: $0.id, name: $0.name, iconURL: connection.allstarrResourceURL($0.iconUrl),
                    glyphURL: connection.allstarrResourceURL($0.glyphUrl)
                )
            },
            // The codec names the sound ("AAC", "ALAC"), as the retired API's details did; a container such as m4a says
            // less.
            audio: format.map {
                AllstarrAudioFacts(
                    codec: $0.codec ?? $0.container, bitDepth: $0.bitDepth,
                    sampleRate: $0.sampleRate, bitrate: $0.bitrate
                )
            }, explicit: explicit, saved: saved,
            keep: .init(state: AllstarrKeepState(rawValue: keep.state) ?? .none, progress: keep.progress),
            match: match.map { .init(state: $0.state, confidence: $0.confidence, authority: $0.authority) },
            lyrics: .init(
                available: lyrics.available, format: lyrics.format.flatMap(AllstarrLyricsFormat.init(rawValue:)),
                source: lyrics.source),
            playCount: playCount, lastPlayedAt: lastPlayedAt
        )
        facts.isOnlyAtProvider = onlyAtProvider?.isSet == true
        return facts
    }

    func playable(connection: JellyfinConnection) -> PlayableTrack {
        PlayableTrack(
            id: libraryItemId ?? aliases.first(where: { $0.hasPrefix("ext-") }) ?? aliases.first ?? id,
            title: title, artist: artists.map(\.name).joined(separator: ", "),
            artistId: artists.first?.pageID, artists: artists.credits,
            album: album?.name, albumId: album?.pageID, discNumber: disc, trackNumber: track,
            duration: durationMs.map { Double($0) / 1_000 }, artworkURL: connection.allstarrResourceURL(artwork?.url),
            trackGain: trackGainDb, albumGain: albumGainDb, container: format?.container, bitrate: format?.bitrate
        )
    }
}

extension [BatchTrack.Ref] {
    /// The artists of a song by several, by the ids their pages open by.
    var credits: [TrackArtist]? { TrackArtist.several(map { ($0.pageID, $0.name) }) }
}
