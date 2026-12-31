import Foundation
import LyricsKit
import Observation
import SongbirdModels

/// Lyrics from LRCLIB (https://lrclib.net), for songs whose server has none, or has them without times. Off until the
/// listener switches it on, because the names of their songs then go to somebody else's server.
///
/// What was found is kept on this device by song, and so is what wasn't, for some days: a song played again asks nobody.
@MainActor
@Observable
public final class LrclibLyrics {
    public static let shared = LrclibLyrics()

    /// Whether LRCLIB may be asked at all.
    public private(set) var isOn: Bool
    /// Whether the listener has said yes or no on the page of a song without lyrics. It asks once.
    public private(set) var offerIsAnswered: Bool
    /// The songs that go without LRCLIB's lyrics, the last one last.
    private var setAside: [String]

    @ObservationIgnored private var remembered: [String: LrclibAnswer] = [:]
    @ObservationIgnored private var recency: [String] = []
    private let client: LrclibClient
    private let cache: ResponseCache
    private let downloads: SavedPageStore
    private let defaults: UserDefaults
    private let mayAsk: @MainActor () -> Bool
    private let sleep: @Sendable (Double) async throws -> Void

    private static let isOnKey = "lyrics.lrclib"
    private static let offerKey = "lyrics.lrclib.offerAnswered"
    private static let setAsideKey = "lyrics.lrclib.setAside"
    private static let mostSetAside = 500
    private static let mostRemembered = 24
    /// About 10 MB at most, and a few bytes for each song there was nothing for.
    private static let found = ResponseCache.Group(name: "lrclib", limit: 400)
    private static let missing = ResponseCache.Group(name: "lrclib-none", limit: 1_000)
    /// Told to wait longer than this, a playing song is over by then, or nearly.
    private static let longestWait = 120.0
    /// Before each request for a song that isn't playing, so a long list of downloads stays well under the 90 requests a
    /// minute LRCLIB allows, and leaves room for the playing song.
    private static let backgroundPause = 0.8

    init(
        client: LrclibClient = LrclibClient(), cache: ResponseCache = .shared, downloads: SavedPageStore = .shared,
        defaults: UserDefaults = .standard, mayAsk: @escaping @MainActor () -> Bool = LrclibLyrics.connectionAllows,
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.client = client
        self.cache = cache
        self.downloads = downloads
        self.defaults = defaults
        self.mayAsk = mayAsk
        self.sleep = sleep
        isOn = defaults.bool(forKey: Self.isOnKey)
        offerIsAnswered = defaults.bool(forKey: Self.offerKey)
        setAside = defaults.stringArray(forKey: Self.setAsideKey) ?? []
    }

    // MARK: What the listener decides

    /// Switched off, what was kept goes too. Lyrics that came with a download stay with it.
    public func switchOn(_ isOn: Bool) {
        self.isOn = isOn
        defaults.set(isOn, forKey: Self.isOnKey)
        answerOffer()
        guard !isOn else { return }
        forget()
        Task { [cache] in await cache.removeAll(in: [Self.found, Self.missing]) }
    }

    public func declineOffer() { answerOffer() }

    private func answerOffer() {
        guard !offerIsAnswered else { return }
        offerIsAnswered = true
        defaults.set(true, forKey: Self.offerKey)
    }

    /// Whether the listener went back to what the server has for this song.
    public func isSetAside(itemID: String, accountID: UUID) -> Bool {
        setAside.contains(Self.setAsideKey(itemID, accountID))
    }

    /// Goes back to what the server has for one song, or from there to LRCLIB's lyrics again.
    public func setAside(_ isSetAside: Bool, itemID: String, accountID: UUID) async {
        if isSetAside, await downloadedLyrics(itemID: itemID, accountID: accountID) != nil {
            await DownloadedLyrics.forget(itemId: itemID, accountId: accountID, store: downloads)
        }
        let key = Self.setAsideKey(itemID, accountID)
        var songs = setAside.filter { $0 != key }
        if isSetAside { songs.append(key) }
        setAside = songs.suffix(Self.mostSetAside)
        defaults.set(setAside, forKey: Self.setAsideKey)
    }

    private static func setAsideKey(_ itemID: String, _ accountID: UUID) -> String {
        "\(accountID.uuidString)|\(itemID)"
    }

    /// Drops what is held in memory, when the caches on the device are cleared.
    public func forget() {
        remembered.removeAll()
        recency.removeAll()
    }

    /// The song to look for, or nil while LRCLIB is switched off or has no say in this song.
    public func song(for track: PlayableTrack, accountID: UUID) -> LrclibSong? {
        guard isOn, !isSetAside(itemID: track.id, accountID: accountID) else { return nil }
        return LrclibSong(track, accountID: accountID)
    }

    // MARK: Beside the server's lyrics

    /// Whether the server's lyrics leave anything for LRCLIB to add.
    static func canAdd(to own: Lyrics?) -> Bool { own.map { $0.timing == .plain || $0.lines.isEmpty } ?? true }

    /// LRCLIB's lyrics where they are better than the server's: any at all where it has none, and timed ones where its own
    /// have no times. Nil where the server's stay.
    static func better(_ found: Lyrics?, than own: Lyrics?) -> Lyrics? {
        guard let found, canAdd(to: own) else { return nil }
        return own?.lines.isEmpty != false || found.timing != .plain ? found : nil
    }

    /// Finishes the server's answer: calls `show` at once with the best lyrics this device knows, and once more if LRCLIB
    /// then has better ones. The page never waits for LRCLIB, which may be slow or gone.
    public func complete(
        _ own: Lyrics?, for song: LrclibSong, isDownloaded: Bool, show: @MainActor (Lyrics?) -> Void
    ) async {
        var best = own
        if Self.canAdd(to: own) {
            let known = await kept(for: song, isDownloaded: isDownloaded)
            guard !Task.isCancelled else { return }
            best = Self.better(known?.lyrics, than: own) ?? own
            show(best)
            if known?.isDue(at: .now) != false, let answer = await ask(song, isPlaying: true) {
                guard !Task.isCancelled else { return }
                if let found = Self.better(answer.lyrics, than: own), found != best {
                    best = found
                    show(found)
                }
            }
        } else {
            show(own)
        }
        if isDownloaded, let best {
            await DownloadedLyrics.keep(best, itemId: song.itemID, accountId: song.accountID, store: downloads)
        }
    }

    /// The best lyrics known without asking anybody, for a song whose server can't be reached or hasn't answered yet.
    public func bestKept(for song: LrclibSong, beside own: Lyrics?, isDownloaded: Bool) async -> Lyrics? {
        guard Self.canAdd(to: own) else { return own }
        return Self.better(await kept(for: song, isDownloaded: isDownloaded)?.lyrics, than: own) ?? own
    }

    /// The same from memory alone.
    public func bestRemembered(for song: LrclibSong, beside own: Lyrics?) -> Lyrics? {
        Self.better(remembered(for: song)?.lyrics, than: own) ?? own
    }

    /// Whether memory alone can say which lyrics are the best.
    public func isSettled(_ song: LrclibSong, beside own: Lyrics?) -> Bool {
        !Self.canAdd(to: own) || remembered(for: song) != nil
    }

    /// The better lyrics for a song that isn't playing, for its download or because it comes next.
    /// - Throws: When LRCLIB wasn't asked, or didn't answer.
    @discardableResult
    func lookUp(_ song: LrclibSong, beside own: Lyrics?) async throws -> Lyrics? {
        guard Self.canAdd(to: own) else { return nil }
        var answer = await kept(for: song)
        if answer?.isDue(at: .now) != false { answer = await ask(song, isPlaying: false) ?? answer }
        guard let answer else { throw URLError(.cannotConnectToHost) }
        return Self.better(answer.lyrics, than: own)
    }

    /// Gives a new download LRCLIB's lyrics where they are better than the server's, which are kept with it already.
    /// - Returns: False when LRCLIB wasn't asked or didn't answer, and it is worth another try.
    public func completeDownload(of song: LrclibSong) async -> Bool {
        let own = await DownloadedLyrics.lyrics(itemId: song.itemID, accountId: song.accountID, store: downloads)
        do {
            if let better = try await lookUp(song, beside: own) {
                await DownloadedLyrics.keep(better, itemId: song.itemID, accountId: song.accountID, store: downloads)
            }
            return true
        } catch {
            return false
        }
    }

    /// The timed lyrics kept for a song that isn't playing. Those without times may stand behind the server's own, which
    /// only the loader of the playing song knows.
    public func timedLyrics(for song: LrclibSong) async -> Lyrics? {
        await kept(for: song)?.lyrics.flatMap { $0.timing == .plain ? nil : $0 }
    }

    /// Whether this song needs no request.
    func isKnown(_ song: LrclibSong) async -> Bool { await kept(for: song)?.isDue(at: .now) == false }

    // MARK: Asking

    /// Never in Offline mode or without a network, and not over a metered connection in Low data mode.
    public static func connectionAllows() -> Bool {
        let network = NetworkMonitor.shared
        return !OfflineGate.isClosed && network.isConnected && !(DataSaver.isOn && network.current == .cellular)
    }

    /// Turned away, a song comes back once, when it may. After that it is left until the next time it is played.
    private func ask(_ song: LrclibSong, isPlaying: Bool) async -> LrclibAnswer? {
        guard isOn, mayAsk() else { return nil }
        do {
            if !isPlaying { try await sleep(Self.backgroundPause) }
            do {
                return try await request(song)
            } catch let resting as LrclibClient.Resting where resting.seconds <= Self.longestWait {
                try await sleep(resting.seconds)
                return try await request(song)
            }
        } catch {
            return nil
        }
    }

    private func request(_ song: LrclibSong) async throws -> LrclibAnswer? {
        try await client.inTurn { [weak self, client] in
            // It may have waited behind other songs, long enough to be switched off or looked up by then.
            guard let self, await isOn, await mayAsk() else { return nil }
            if let known = await remembered(for: song), !known.isDue(at: .now) { return known }
            return await keep(LrclibAnswer(try await client.record(for: song), for: song), for: song)
        }
    }

    // MARK: What is kept

    private func remembered(for song: LrclibSong) -> LrclibAnswer? {
        let key = memoryKey(song)
        guard let answer = remembered[key] else { return nil }
        touch(key)
        return answer
    }

    /// The answer kept on this device: in the cache, or with the song's download, which outlasts it.
    private func kept(for song: LrclibSong, isDownloaded: Bool = false) async -> LrclibAnswer? {
        if let answer = remembered(for: song) { return answer }
        var answer = await cached(song, in: Self.found)
        if answer == nil, isDownloaded,
            let lyrics = await downloadedLyrics(itemID: song.itemID, accountID: song.accountID)
        {
            answer = LrclibAnswer(lyrics: lyrics)
        }
        if answer == nil { answer = await cached(song, in: Self.missing) }
        if let answer { remember(answer, for: song) }
        return answer
    }

    private func cached(_ song: LrclibSong, in group: ResponseCache.Group) async -> LrclibAnswer? {
        await cache.load(LrclibAnswer.self, accountID: song.accountID, key: song.key, group: group)
    }

    private func downloadedLyrics(itemID: String, accountID: UUID) async -> Lyrics? {
        let lyrics = await DownloadedLyrics.lyrics(itemId: itemID, accountId: accountID, store: downloads)
        return lyrics?.isFromLrclib == true ? lyrics : nil
    }

    private func keep(_ answer: LrclibAnswer, for song: LrclibSong) async -> LrclibAnswer {
        // Switched off while it was on its way.
        guard isOn else { return answer }
        var answer = answer
        // Lyrics that are gone from LRCLIB by now are still this song's.
        if answer.lyrics == nil, let earlier = remembered(for: song)?.lyrics { answer = LrclibAnswer(lyrics: earlier) }
        remember(answer, for: song)
        try? await cache.save(
            answer, accountID: song.accountID, key: song.key,
            group: answer.lyrics == nil ? Self.missing : Self.found)
        return answer
    }

    private func remember(_ answer: LrclibAnswer, for song: LrclibSong) {
        let key = memoryKey(song)
        remembered[key] = answer
        touch(key)
        while recency.count > Self.mostRemembered { remembered[recency.removeFirst()] = nil }
    }

    private func touch(_ key: String) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }

    private func memoryKey(_ song: LrclibSong) -> String { "\(song.accountID.uuidString)|\(song.key)" }
}

/// What LRCLIB said about a song.
struct LrclibAnswer: Codable, Equatable, Sendable {
    /// Nil when it has none, or says the song is instrumental.
    let lyrics: Lyrics?
    let isInstrumental: Bool
    let askedAt: Date

    init(lyrics: Lyrics?, isInstrumental: Bool = false, askedAt: Date = .now) {
        self.lyrics = lyrics
        self.isInstrumental = isInstrumental
        self.askedAt = askedAt
    }

    init(_ record: LrclibRecord?, for song: LrclibSong) {
        self.init(lyrics: record?.lyrics(songLength: song.length), isInstrumental: record?.isInstrumental == true)
    }

    /// Whether it is worth asking again. Missing songs do get added, line times get word times, and a song with a singer
    /// is marked as instrumental now and then.
    func isDue(at date: Date) -> Bool {
        let days: Double
        switch lyrics?.timing {
        case .word?: return false
        case .line?, .plain?: days = 30
        case nil: days = isInstrumental ? 30 : 7
        }
        return !(0...(days * 86_400)).contains(date.timeIntervalSince(askedAt))
    }
}
