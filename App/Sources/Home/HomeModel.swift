import Foundation
import Observation
import ServerKit
import SongbirdModels

/// Optional sections and controls follow the current server's feature snapshot.
struct MusicFeatureVisibility: Equatable {
    let music: MusicServerCapabilities
    let allstarr: AllstarrCapabilities?
    /// Whether songs get lyrics from LRCLIB, also on a server that has none itself.
    var usesLrclib = false

    var showsLyrics: Bool { music.lyrics || usesLrclib }
    var showsLyricSearch: Bool { music.lyrics && allstarr?.supports(.lyricsSearch) == true }
    var showsSimilarAlbums: Bool { music.similarAlbums }
    var showsRadio: Bool { music.similarTracks }
    var showsPlaylistPins: Bool { music.playlistPins }
    var showsPlaylistEditing: Bool { music.playlistEditing }
    var showsMusicFolders: Bool { music.musicFolders }
    var showsForYou: Bool {
        (music.mixes && allstarr?.supports(.mixes) == true)
            || [AllstarrCapabilities.Feature.releases, .stats, .taste].contains { allstarr?.supports($0) == true }
    }

    var homeSections: Set<HomeLoadingSection> {
        var sections: Set<HomeLoadingSection> = []
        // Any server the app knows something about has songs to start.
        if music != MusicServerCapabilities() { sections.insert(.playNow) }
        if music.mixes, allstarr?.supports(.mixes) == true { sections.insert(.mixes) }
        if music.jumpBackIn { sections.insert(.jumpBackIn) }
        if music.recentPlays { sections.insert(.recentlyPlayed) }
        if music.homeAlbums { sections.formUnion([.recentlyAdded, .mostPlayed]) }
        if allstarr?.supports(.releases) == true { sections.insert(.releases) }
        return sections
    }
}

extension AccountManager {
    var musicFeatures: MusicFeatureVisibility {
        MusicFeatureVisibility(
            music: currentMusicCapabilities ?? MusicServerCapabilities(),
            allstarr: currentServerKind == .allstarr ? currentCapabilities : nil,
            usesLrclib: LrclibLyrics.shared.isOn && canUseLrclib
        )
    }
}

struct HomeSourceID: Hashable, Sendable {
    let accountID: UUID?
    let address: URL?
    let userID: String?
    let isAllstarr: Bool?
    let supportsMixes: Bool
    let supportsReleases: Bool
    let supportsHistory: Bool
    let musicLibraryIDs: [String]?
    let musicCapabilities: MusicServerCapabilities
    let credentialGeneration: UUID?

    init(accountID: UUID?, connection: JellyfinConnection?, capabilities: AllstarrCapabilities? = nil) {
        // Jellyfin's native features remain known while its address is unavailable.
        let nativeCapabilities =
            connection?.musicLibrary.capabilities
            ?? MusicServerCapabilities(
                recentPlays: true, jumpBackIn: true, homeAlbums: true, mixes: true, lyrics: true,
                similarTracks: true, similarAlbums: true, playlistEditing: true,
                playlistPins: true, musicFolders: true
            )
        self.init(
            accountID: accountID, musicConnection: connection.map(MusicAccountConnection.init),
            capabilities: capabilities, musicCapabilities: nativeCapabilities
        )
    }

    init(
        accountID: UUID?, musicConnection connection: MusicAccountConnection?,
        capabilities: AllstarrCapabilities? = nil,
        musicCapabilities: MusicServerCapabilities? = nil
    ) {
        self.accountID = accountID
        address = connection?.baseURL
        userID = connection?.userId
        musicLibraryIDs = connection?.musicLibraryIds
        isAllstarr = connection?.isAllstarr ?? (capabilities != nil ? true : nil)
        let nativeCapabilities = musicCapabilities ?? connection?.capabilities ?? MusicServerCapabilities()
        supportsMixes = isAllstarr == true && nativeCapabilities.mixes && capabilities?.supports(.mixes) == true
        supportsReleases = isAllstarr == true && capabilities?.supports(.releases) == true
        supportsHistory = connection?.isAllstarr == true && capabilities?.supports(.history) == true
        self.musicCapabilities = nativeCapabilities
        credentialGeneration = connection?.credentialGeneration
    }

    /// The app's own mixes, from a server that keeps none for the listener. They are the first Play now cards.
    var makesOwnMixes: Bool { musicCapabilities.mixes && !supportsMixes }

    /// The sections this server can fill, whether or not the listener shows them (`HomeArrangement`).
    var visibleSections: Set<HomeLoadingSection> {
        var sections = MusicFeatureVisibility(music: musicCapabilities, allstarr: nil).homeSections
        if supportsMixes { sections.insert(.mixes) }
        if supportsReleases { sections.insert(.releases) }
        return sections
    }
}

struct HomeStoredMix: Identifiable, Hashable, Sendable {
    let summary: AllstarrMix
    let coverURLs: [URL]
    var id: String { summary.id }
    var isReady: Bool { summary.state == .ready }

    var unavailableReason: String? {
        switch summary.state {
        case .ready: nil
        case .building: String(localized: "Your mix is being built")
        case .needsListening: String(localized: "Keep listening to build this mix")
        case .empty: String(localized: "No songs in this mix yet")
        }
    }
}

/// Home's sections, in the order they have until the listener arranges them. Their names are saved with that
/// arrangement, so they stay as they are.
enum HomeLoadingSection: String, CaseIterable, Hashable, Sendable {
    case mixes, playNow, jumpBackIn, recentlyPlayed, releases, recentlyAdded, mostPlayed

    var title: String {
        switch self {
        case .mixes: String(localized: "Made for you", comment: "A section of Home.")
        case .playNow: String(localized: "Play now", comment: "A section of Home: cards that start music with a tap.")
        case .jumpBackIn: String(localized: "Jump back in", comment: "A section of Home.")
        case .recentlyPlayed: String(localized: "Recently played", comment: "A section of Home.")
        case .releases: String(localized: "New releases", comment: "A section of Home.")
        case .recentlyAdded: String(localized: "Recently added", comment: "A section of Home.")
        case .mostPlayed: String(localized: "Most played", comment: "A section of Home.")
        }
    }
}

private enum HomeSectionUpdate: Sendable {
    /// The app's own mixes, where it makes any, and what the other cards start.
    case playNow(mixes: [Mix]?, cards: HomePlayNow?)
    case jumpBackIn([JumpBackInItem]?)
    case recentlyPlayed([RecentPlay]?)
    case history(HomeSectionResults)
    case storedMixes([HomeStoredMix]?)
    case releases(HomeReleasesSnapshot?)
    case recentlyAdded([AlbumSummary]?)
    case mostPlayed([AlbumSummary]?)
}

/// When the sections that are kept for a while were read, saved for the next launch.
private struct HomeKeptSections: Codable, Sendable {
    /// What they were read from: other music libraries, or a server without mixes of its own, make other sections.
    let musicLibraryIDs: [String]?
    let makesOwnMixes: Bool
    let readAt: [String: Date]
}

@MainActor
final class HomeFirstLoad {
    static let shared = HomeFirstLoad()

    private struct Source: Equatable {
        let accountID: UUID?
        let address: URL?
    }

    private struct Waiter {
        let source: Source
        let continuation: CheckedContinuation<Void, Never>
        let timeout: Task<Void, Never>
    }

    private var source: Source?
    private var isFinished = false
    private var waiters: [UUID: Waiter] = [:]
    private var shelves:
        (source: Source, jumpBackIn: [JumpBackInItem], recentlyPlayed: [RecentPlay], at: ContinuousClock.Instant)?

    /// Keeps what Home's load showed on its two recent shelves, so the widgets show the same lists without asking the
    /// server for them again a second later (the full tour saw both asked twice in every launch).
    func record(jumpBackIn: [JumpBackInItem], recentlyPlayed: [RecentPlay], accountID: UUID?, address: URL?) {
        shelves = (Source(accountID: accountID, address: address), jumpBackIn, recentlyPlayed, .now)
    }

    /// Home's recent shelves for this account and address, when Home loaded them within `interval`.
    func recentShelves(
        accountID: UUID?, address: URL?, within interval: Duration
    ) -> (jumpBackIn: [JumpBackInItem], recentlyPlayed: [RecentPlay])? {
        guard let shelves, shelves.source == Source(accountID: accountID, address: address),
            shelves.at.duration(to: .now) < interval
        else { return nil }
        return (shelves.jumpBackIn, shelves.recentlyPlayed)
    }

    func use(accountID: UUID?, address: URL?) {
        let next = Source(accountID: accountID, address: address)
        guard source != next else { return }
        source = next
        isFinished = false
    }

    func finish(accountID: UUID?, address: URL?) {
        let finished = Source(accountID: accountID, address: address)
        guard source == finished else { return }
        isFinished = true
        let ready = waiters.filter { $0.value.source == finished }.map(\.key)
        for id in ready { resume(id) }
    }

    func wait(accountID: UUID?, address: URL?, until deadline: ContinuousClock.Instant) async {
        guard !Task.isCancelled, accountID != nil else { return }
        use(accountID: accountID, address: address)
        guard !isFinished, ContinuousClock.now < deadline else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    self?.resume(id)
                }
                waiters[id] = Waiter(
                    source: Source(accountID: accountID, address: address), continuation: continuation, timeout: timeout
                )
            }
        } onCancel: {
            Task { @MainActor in self.resume(id) }
        }
    }

    private func resume(_ id: UUID) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.timeout.cancel()
        waiter.continuation.resume()
    }
}

@MainActor
@Observable
final class HomeModel {
    private(set) var source: HomeSourceID?
    private(set) var feed: HomeFeed?
    private(set) var isLoading = true
    private(set) var hasError = false
    /// The sections whose load failed.
    private(set) var failedSections: [HomeLoadingSection] = []
    private(set) var storedMixes: [HomeStoredMix]?
    private(set) var releases: [AllstarrRelease] = []
    private(set) var followedArtistCount = 0
    private(set) var playNow: HomePlayNow?
    private(set) var loadingMixID: String?
    private(set) var loadingSections: Set<HomeLoadingSection> = [.playNow, .jumpBackIn, .recentlyPlayed]
    /// True while Home is drawn from what it last saved and the server isn't asked: Offline mode, or a server that
    /// doesn't answer.
    private(set) var isOffline = false
    /// The play Home put on top of Recently played itself, until the server's list has it (`keeping`).
    private var notedPlay: RecentPlay?
    /// Offline, the sections nothing was ever saved for. They keep their place, drawn as empty placeholders.
    private(set) var emptySections: Set<HomeLoadingSection> = []
    /// Offline, the songs of each Made for you mix that was opened before, by the mix's id: what says whether a
    /// mix has anything on the phone to play.
    private(set) var savedMixSongs: [String: [String]] = [:]
    /// Offline, the favorites the Favorites page last saved.
    private(set) var savedFavorites: [PlayableTrack] = []
    private var loadedSections: Set<HomeLoadingSection> = []
    private var library: (any MusicLibraryClient)?
    private var service: AllstarrService?
    private var history: AllstarrHistory?
    /// When each section was last asked for, also where that failed.
    private var askedAt: [HomeLoadingSection: Date] = [:]
    /// When the sections that are kept for a while were read whole (`keptFor`).
    private var readAt: [HomeLoadingSection: Date] = [:]
    /// The listener's changes to the favorites when they were counted for their card.
    private var countedFavoriteChanges = 0
    /// False after a change of account, which asks for everything anew.
    private var restoresReadTimes = true
    private var restoredSource: HomeSourceID?
    private var hasFinishedFirstLoad = false
    private var requestID: UUID?
    private var fetchTask: Task<Void, Never>?
    /// The sections `fetchTask` asks for.
    private var asking: Set<HomeLoadingSection> = []
    private var mixTask: Task<Mix, Error>?
    private var mixRequestID: UUID?
    private let makeLibrary: @Sendable (JellyfinConnection) -> any MusicLibraryClient
    private let firstLoad: HomeFirstLoad
    private let savedPages: SavedPageStore
    private let offlineMode: OfflineModeMemory
    private let arrangements: HomeArrangements
    private let favorites: SongFavoriteMemory
    private let isForCar: Bool

    /// Play now asks the most and Most played reads the longest list, and neither changes much in an hour.
    static let keptFor: TimeInterval = 60 * 60
    private static let keptSections: Set<HomeLoadingSection> = [.playNow, .mostPlayed]

    /// `isForCar` loads for the car's Home (`sections(of:)`).
    init(
        makeLibrary: @escaping @Sendable (JellyfinConnection) -> any MusicLibraryClient = { $0.musicLibrary },
        firstLoad: HomeFirstLoad = .shared,
        savedPages: SavedPageStore = .shared,
        offlineMode: OfflineModeMemory = .shared,
        arrangements: HomeArrangements = .shared,
        favorites: SongFavoriteMemory = .shared,
        isForCar: Bool = false
    ) {
        self.makeLibrary = makeLibrary
        self.firstLoad = firstLoad
        self.savedPages = savedPages
        self.offlineMode = offlineMode
        self.arrangements = arrangements
        self.favorites = favorites
        self.isForCar = isForCar
    }

    /// The sections this Home can show from `source`. The car has no New releases, of Play now only the app's own
    /// mixes, and albums only from a server that keeps lists of them.
    private func sections(of source: HomeSourceID) -> Set<HomeLoadingSection> {
        var sections = source.visibleSections
        guard isForCar else { return sections }
        sections.remove(.releases)
        if !source.makesOwnMixes { sections.remove(.playNow) }
        if !source.musicCapabilities.albumLists { sections.subtract([.recentlyAdded, .mostPlayed]) }
        return sections
    }

    /// The sections to ask for: the ones the listener hasn't hidden.
    private var wantedSections: Set<HomeLoadingSection> {
        guard let source else { return [] }
        let sections = sections(of: source)
        return isForCar ? sections : Set(arrangements.arrangement(for: source.accountID).shown(of: sections))
    }

    /// The wanted sections last asked for `interval` ago or longer. One that is kept waits for its hour.
    private func dueSections(after interval: TimeInterval = 60, now: Date) -> Set<HomeLoadingSection> {
        wantedSections.filter { section in
            // A clock set back would keep them for longer than the hour.
            if let age = readAt[section].map(now.timeIntervalSince), (0..<Self.keptFor).contains(age),
                section != .playNow || isForCar || countedFavoriteChanges == favorites.changes
            {
                return false
            }
            return askedAt[section].map { now.timeIntervalSince($0) >= interval } ?? true
        }
    }

    func load(
        connection: JellyfinConnection?, source: HomeSourceID,
        capabilities: AllstarrCapabilities? = nil, now: Date = .now
    ) async {
        await load(
            musicConnection: connection.map(MusicAccountConnection.init), source: source, capabilities: capabilities,
            now: now)
    }

    /// `isOffline` draws Home from what it last saved and asks the server nothing (`showSaved`).
    func load(
        musicConnection: MusicAccountConnection?, source: HomeSourceID,
        capabilities: AllstarrCapabilities? = nil, isOffline: Bool = false, now: Date = .now
    ) async {
        await prepare(musicConnection: musicConnection, source: source, capabilities: capabilities)
        guard self.source == source, !Task.isCancelled else { return }
        if isOffline {
            await showSaved(source: source)
            return
        }
        if self.isOffline {
            // The server is back: the sections are asked again at once, whenever the last attempt was.
            self.isOffline = false
            emptySections = []
            savedMixSongs = [:]
            savedFavorites = []
            askedAt = [:]
        }
        if let fetchTask {
            await fetchTask.value
            // The load it joined failed: the next visit asks again.
            guard self.source == source, !Task.isCancelled, !hasError else { return }
        }
        // A section the listener has just switched on was never asked for.
        let due = dueSections(now: now)
        guard !due.isEmpty || isLoading else { return }
        await ask(for: due, now: now)
    }

    func startFirstLoad(now: Date = .now) {
        guard !Task.isCancelled, let source, fetchTask == nil else { return }
        // This runs at launch, before the account's Offline mode switch has been read from the database; a launch
        // with the switch last seen on asks nothing here, and Home's own load decides once the switch is known.
        guard !isOffline, !offlineMode.isOn(for: source.accountID) else { return }
        let due = dueSections(now: now)
        guard !due.isEmpty || isLoading else { return }
        _ = startLoad(of: due, now: now)
    }

    func prepare(
        connection: JellyfinConnection?, source: HomeSourceID,
        capabilities: AllstarrCapabilities? = nil
    ) async {
        await prepare(
            musicConnection: connection.map(MusicAccountConnection.init), source: source, capabilities: capabilities)
    }

    func prepare(
        musicConnection connection: MusicAccountConnection?, source: HomeSourceID,
        capabilities: AllstarrCapabilities? = nil
    ) async {
        guard !Task.isCancelled else { return }
        library = connection.map { connection in
            connection.jellyfin.map(makeLibrary) ?? connection.musicLibrary
        }
        let allstarr = connection?.jellyfin.flatMap { $0.isAllstarr ? $0 : nil }
        service = allstarr.map { AllstarrService(connection: $0, capabilities: capabilities) }
        history = allstarr.flatMap { AllstarrHistory(connection: $0, capabilities: capabilities) }
        if self.source != source {
            let previous = self.source
            fetchTask?.cancel()
            fetchTask = nil
            mixTask?.cancel()
            mixTask = nil
            mixRequestID = nil
            loadingMixID = nil
            requestID = nil
            self.source = source
            firstLoad.use(accountID: source.accountID, address: source.address)
            isLoading = true
            restoredSource = nil
            askedAt = [:]
            hasError = false
            failedSections = []
            emptySections = []
            if previous == nil || previous?.accountID != source.accountID {
                savedMixSongs = [:]
                savedFavorites = []
                notedPlay = nil
                playNow = nil
                readAt = [:]
                restoresReadTimes = previous == nil
                feed = nil
                storedMixes = source.supportsMixes ? [] : nil
                releases = []
                followedArtistCount = 0
                loadedSections = []
                hasFinishedFirstLoad = false
            } else {
                if previous?.supportsMixes != source.supportsMixes {
                    // The server's stored mixes and the app's own are different lists. When the server's
                    // capabilities arrive after a sign-in, the app's mixes already shown would otherwise stay
                    // until the stored list answers, and Made for you would open them; the stored list's saved
                    // copy, or its placeholders, take their place instead.
                    storedMixes = source.supportsMixes ? [] : nil
                    loadedSections.remove(.mixes)
                    // The app's own become cards of Play now again.
                    if source.makesOwnMixes {
                        loadedSections.remove(.playNow)
                        readAt[.playNow] = nil
                    }
                }
                if previous?.musicLibraryIDs != source.musicLibraryIDs {
                    // Counted in other music libraries.
                    playNow = nil
                    readAt = [:]
                    loadedSections.remove(.playNow)
                }
                if !source.supportsReleases {
                    releases = []
                    loadedSections.remove(.releases)
                }
            }
            updateFeed(
                mixes: source.makesOwnMixes ? nil : [],
                jump: source.visibleSections.contains(.jumpBackIn) ? nil : [],
                recent: source.visibleSections.contains(.recentlyPlayed) ? nil : [],
                albums: sections(of: source).contains(.recentlyAdded) ? nil : HomeAlbums()
            )
            if !source.visibleSections.contains(.mixes) { storedMixes = nil }
            loadedSections.formIntersection(sections(of: source))
            loadingSections = hasFinishedFirstLoad ? [] : wantedSections.subtracting(loadedSections)
        }
        if restoredSource != source {
            await restoreCache(source: source)
            guard self.source == source, !Task.isCancelled else { return }
            restoredSource = source
        }
    }

    /// Asks for every section Home shows, those kept for a while too.
    func refresh(now: Date = .now) async {
        await ask(for: wantedSections, now: now)
    }

    /// A load under way that asks for less comes to its end first.
    private func ask(for sections: Set<HomeLoadingSection>, now: Date) async {
        let requestSource = source
        while let fetchTask, !asking.isSuperset(of: sections) {
            await fetchTask.value
            guard source == requestSource, !Task.isCancelled else { return }
        }
        await startLoad(of: sections, now: now)?.value
    }

    private func startLoad(of asked: Set<HomeLoadingSection>, now: Date) -> Task<Void, Never>? {
        // Offline, Home is what it saved: a pull, a quiet reload or a changed cover asks the server nothing.
        guard !isOffline else { return nil }
        guard requestID == nil else { return fetchTask }
        let request = UUID()
        requestID = request
        asking = asked
        for section in asked { askedAt[section] = now }
        let favoriteChanges = favorites.changes
        isLoading = true
        hasError = false
        loadingSections = hasFinishedFirstLoad ? [] : asked.subtracting(loadedSections)
        // Keep a refresh across tab changes; changing accounts cancels the request.
        let task = Task { [library, service, history, source, playNow, isForCar] in
            defer {
                if self.requestID == request {
                    self.fetchTask = nil
                    self.asking = []
                    self.requestID = nil
                    self.isLoading = false
                    self.loadingSections = []
                    self.hasFinishedFirstLoad = true
                    let shelves: Set<HomeLoadingSection> = [.jumpBackIn, .recentlyPlayed]
                    if let feed = self.feed, asked.isSuperset(of: shelves), self.loadedSections.isSuperset(of: shelves)
                    {
                        self.firstLoad.record(
                            jumpBackIn: feed.jumpBackIn, recentlyPlayed: feed.recentlyPlayed,
                            accountID: source?.accountID, address: source?.address
                        )
                    }
                    self.firstLoad.finish(accountID: source?.accountID, address: source?.address)
                }
            }
            guard let library else {
                self.hasError = self.loadedSections.isEmpty
                if self.hasError { self.askedAt = [:] }
                return
            }
            await withTaskGroup(of: HomeSectionUpdate.self) { group in
                if asked.contains(.mixes) {
                    group.addTask { .storedMixes(await Self.loadMixes(service: service, enabled: true)) }
                }
                let makesOwnMixes = source?.makesOwnMixes == true
                if asked.contains(.playNow) {
                    // One answer for the whole row: cards that came later pushed the ones before them aside.
                    group.addTask {
                        async let mixes = makesOwnMixes ? try? library.homeMixes(now: now) : nil
                        async let cards = isForCar ? nil : try? library.homePlayNow(known: playNow, now: now)
                        return .playNow(mixes: await mixes, cards: await cards)
                    }
                }
                let asksJumpBackIn = asked.contains(.jumpBackIn)
                let asksRecentPlays = asked.contains(.recentlyPlayed)
                if let history, asksJumpBackIn || asksRecentPlays {
                    group.addTask {
                        .history(
                            await library.homeListeningHistory(
                                history, service: service, includesJumpBackIn: asksJumpBackIn))
                    }
                } else {
                    if asksJumpBackIn {
                        group.addTask { .jumpBackIn(try? await library.homeJumpBackIn()) }
                    }
                    if asksRecentPlays {
                        group.addTask { .recentlyPlayed(try? await library.homeRecentPlays()) }
                    }
                }
                // Newest among the cards plays them too.
                if asked.contains(.recentlyAdded)
                    || asked.contains(.playNow) && !isForCar && source?.musicCapabilities.homeAlbums == true
                {
                    group.addTask { .recentlyAdded(try? await library.homeNewestAlbums()) }
                }
                if asked.contains(.mostPlayed) {
                    group.addTask { .mostPlayed(try? await library.homeMostPlayedAlbums()) }
                }
                if asked.contains(.releases) {
                    group.addTask {
                        let inbox = await Self.loadReleases(service: service, enabled: true)
                        return .releases(
                            inbox.map {
                                HomeReleasesSnapshot(
                                    releases: $0.releases.snapshot, followedArtistCount: $0.followedArtists.count)
                            })
                    }
                }
                for await update in group {
                    guard self.requestID == request, self.source == source, !Task.isCancelled else { continue }
                    if case .playNow(_, let cards) = update, cards != nil || isForCar {
                        self.countedFavoriteChanges = favoriteChanges
                    }
                    await self.apply(update, asked: asked, accountID: source?.accountID)
                }
            }
            guard self.requestID == request else { return }
            // Newest among the cards failed, and no row of its own asks for the albums again.
            if asked.contains(.playNow), !asked.contains(.recentlyAdded), self.failedSections.contains(.recentlyAdded) {
                self.readAt[.playNow] = nil
            }
            if !asked.isDisjoint(with: Self.keptSections) { await self.saveReadTimes() }
            guard self.requestID == request else { return }
            self.hasError = self.loadedSections.isEmpty && !self.wantedSections.isEmpty
            // With nothing to show, the next visit asks again instead of repeating the message for a minute.
            if self.hasError { self.askedAt = [:] }
        }
        fetchTask = task
        return task
    }

    private func restoreCache(source: HomeSourceID) async {
        let accountID = source.accountID
        async let mixes = ScreenResponseCache.load([Mix].self, accountID: accountID, key: "home.mixes")
        async let jump = ScreenResponseCache.load([JumpBackInItem].self, accountID: accountID, key: "home.jump")
        async let recent = ScreenResponseCache.load([RecentPlay].self, accountID: accountID, key: "home.recent")
        async let stored = ScreenResponseCache.load(
            [HomeStoredMix].self, accountID: accountID, key: "home.stored-mixes")
        async let cards = cachedPlayNow(source: source)
        let cached = await (mixes, jump, recent, stored, cards)
        guard self.source == source, !Task.isCancelled else { return }
        if source.supportsMixes, !loadedSections.contains(.mixes), let stored = cached.3 {
            storedMixes = stored
            loadedSections.insert(.mixes)
        }
        restorePlayNow(mixes: cached.0, cards: cached.4, source: source)
        if source.musicCapabilities.jumpBackIn, !loadedSections.contains(.jumpBackIn), let jump = cached.1 {
            updateFeed(jump: jump)
            loadedSections.insert(.jumpBackIn)
        }
        if source.musicCapabilities.recentPlays, !loadedSections.contains(.recentlyPlayed), let recent = cached.2 {
            updateFeed(recent: recent)
            loadedSections.insert(.recentlyPlayed)
        }
        if sections(of: source).contains(.recentlyAdded) {
            async let added = ScreenResponseCache.load(
                [AlbumSummary].self, accountID: accountID, key: "home.albums.added")
            async let played = ScreenResponseCache.load(
                [AlbumSummary].self, accountID: accountID, key: "home.albums.played")
            let albums = await (added, played)
            guard self.source == source, !Task.isCancelled else { return }
            showAlbums(added: albums.0, played: albums.1)
        }
        await restoreReadTimes(source: source)
        guard self.source == source, !Task.isCancelled else { return }
        if source.supportsReleases, !loadedSections.contains(.releases), let accountID,
            let inbox = await ResponseCache.shared.load(
                HomeReleasesSnapshot.self, accountID: accountID, key: "home.releases"),
            self.source == source, !Task.isCancelled
        {
            releases = [AllstarrRelease](snapshot: inbox.releases)
            followedArtistCount = inbox.followedArtistCount
            loadedSections.insert(.releases)
        }
        loadingSections.subtract(loadedSections)
    }

    /// Shows the rows of albums from their saved copies, each unless it is there already.
    private func showAlbums(added: [AlbumSummary]?, played: [AlbumSummary]?) {
        var albums = feed?.albums ?? HomeAlbums()
        if let added, loadedSections.insert(.recentlyAdded).inserted { albums.recentlyAdded = added }
        if let played, loadedSections.insert(.mostPlayed).inserted { albums.mostPlayed = played }
        updateFeed(albums: albums)
    }

    private static let readTimesKey = "home.read-at"

    /// The sections kept for a while that the saved copies filled stay as they are for the rest of their hour.
    private func restoreReadTimes(source: HomeSourceID) async {
        guard !isForCar, restoresReadTimes, let accountID = source.accountID,
            let kept = await ResponseCache.shared.load(
                HomeKeptSections.self, accountID: accountID, key: Self.readTimesKey),
            self.source == source, !Task.isCancelled, kept.musicLibraryIDs == source.musicLibraryIDs,
            kept.makesOwnMixes == source.makesOwnMixes
        else { return }
        for section in Self.keptSections.intersection(loadedSections) where readAt[section] == nil {
            readAt[section] = kept.readAt[section.rawValue]
        }
    }

    /// The car's Home shares the saved copies but hasn't all of Play now, so its times say nothing about them.
    private func saveReadTimes() async {
        guard !isForCar, !Task.isCancelled, let source, let accountID = source.accountID else { return }
        let kept = HomeKeptSections(
            musicLibraryIDs: source.musicLibraryIDs, makesOwnMixes: source.makesOwnMixes,
            readAt: Dictionary(uniqueKeysWithValues: readAt.map { ($0.key.rawValue, $0.value) }))
        try? await ResponseCache.shared.save(kept, accountID: accountID, key: Self.readTimesKey)
    }

    private func cachedPlayNow(source: HomeSourceID) async -> HomePlayNow? {
        guard !isForCar, let accountID = source.accountID else { return nil }
        return await ResponseCache.shared.load(
            HomePlayNow.self, accountID: accountID,
            key: SavedPages.key("home.play-now", libraries: source.musicLibraryIDs))
    }

    /// Fills the Play now cards from their saved copies. The row waits for both of its halves, as when it loads.
    private func restorePlayNow(mixes: [Mix]?, cards: HomePlayNow?, source: HomeSourceID) {
        guard !loadedSections.contains(.playNow) else { return }
        if source.makesOwnMixes, let mixes { updateFeed(mixes: mixes) }
        if let cards { playNow = cards }
        let hasMixes = !source.makesOwnMixes || mixes != nil
        if hasMixes, isForCar ? source.makesOwnMixes : cards != nil { loadedSections.insert(.playNow) }
    }

    /// Draws Home from what its last successful loads saved and asks the server nothing: how Home is shown in
    /// Offline mode and while the server doesn't answer: the same page, not a page of downloads.
    /// A section nothing was ever saved for keeps its place as an empty placeholder.
    private func showSaved(source: HomeSourceID) async {
        isOffline = true
        // A load under way would only time out, or in Offline mode use data the listener switched off.
        fetchTask?.cancel()
        fetchTask = nil
        requestID = nil
        await restoreSaved(source: source)
        guard self.source == source, !Task.isCancelled else { return }
        var mixSongs: [String: [String]] = [:]
        for mix in storedMixes ?? [] where mix.isReady {
            if let saved = await SavedMixes.mix(
                mix.id, accountID: source.accountID, store: savedPages)
            {
                mixSongs[mix.id] = saved.tracks.map(\.id)
            }
        }
        let favorites =
            isForCar
            ? []
            : await FavoriteSongs.saved(
                accountID: source.accountID, libraries: source.musicLibraryIDs, store: savedPages
            ).map(\.track)
        guard self.source == source, !Task.isCancelled else { return }
        if savedMixSongs != mixSongs { savedMixSongs = mixSongs }
        if savedFavorites != favorites { savedFavorites = favorites }
        isLoading = false
        hasError = false
        failedSections = []
        loadingSections = []
        emptySections = sections(of: source).subtracting(loadedSections)
        firstLoad.finish(accountID: source.accountID, address: source.address)
    }

    /// Fills the sections the cache had no copy of from the pages saved in Application Support, which iOS doesn't
    /// purge.
    private func restoreSaved(source: HomeSourceID) async {
        let accountID = source.accountID
        let libraries = source.musicLibraryIDs
        let store = savedPages
        let mixesKey = SavedPages.key("home.mixes", libraries: libraries)
        let jumpKey = SavedPages.key("home.jump", libraries: libraries)
        let recentKey = SavedPages.key("home.recent", libraries: libraries)
        let storedKey = SavedPages.key("home.stored-mixes", libraries: libraries)
        let releasesKey = SavedPages.key("home.releases", libraries: libraries)
        let cardsKey = SavedPages.key("home.play-now", libraries: libraries)
        async let mixes = SavedPages.page([Mix].self, accountID: accountID, key: mixesKey, store: store)
        async let jump = SavedPages.page([JumpBackInItem].self, accountID: accountID, key: jumpKey, store: store)
        async let recent = SavedPages.page([RecentPlay].self, accountID: accountID, key: recentKey, store: store)
        async let stored = SavedPages.page([HomeStoredMix].self, accountID: accountID, key: storedKey, store: store)
        async let inbox = SavedPages.snapshot(
            HomeReleasesSnapshot.self, accountID: accountID, key: releasesKey, store: store)
        async let cards = SavedPages.snapshot(HomePlayNow.self, accountID: accountID, key: cardsKey, store: store)
        let saved = await (mixes, jump, recent, stored, inbox, cards)
        guard self.source == source, !Task.isCancelled else { return }
        if source.supportsMixes, !loadedSections.contains(.mixes), let stored = saved.3.value {
            storedMixes = stored
            loadedSections.insert(.mixes)
        }
        restorePlayNow(
            mixes: saved.0.value ?? feed?.madeForYou, cards: saved.5.value ?? playNow, source: source)
        if source.musicCapabilities.jumpBackIn, !loadedSections.contains(.jumpBackIn), let jump = saved.1.value {
            updateFeed(jump: jump)
            loadedSections.insert(.jumpBackIn)
        }
        if source.musicCapabilities.recentPlays, !loadedSections.contains(.recentlyPlayed), let recent = saved.2.value {
            updateFeed(recent: recent)
            loadedSections.insert(.recentlyPlayed)
        }
        if sections(of: source).contains(.recentlyAdded) {
            let addedKey = SavedPages.key("home.albums.added", libraries: libraries)
            let playedKey = SavedPages.key("home.albums.played", libraries: libraries)
            async let added = SavedPages.page([AlbumSummary].self, accountID: accountID, key: addedKey, store: store)
            async let played = SavedPages.page([AlbumSummary].self, accountID: accountID, key: playedKey, store: store)
            let albums = await (added.value, played.value)
            guard self.source == source, !Task.isCancelled else { return }
            showAlbums(added: albums.0, played: albums.1)
        }
        if source.supportsReleases, !loadedSections.contains(.releases), let inbox = saved.4.value {
            releases = [AllstarrRelease](snapshot: inbox.releases)
            followedArtistCount = inbox.followedArtistCount
            loadedSections.insert(.releases)
        }
    }

    /// Keeps a section's fresh contents where iOS doesn't purge them, for when the server can't be asked.
    private func keep<Value: ResponseCacheable>(
        _ value: Value, as page: String, accountID: UUID?, libraries: [String]?
    ) async {
        await SavedPages.save(
            value, accountID: accountID, key: SavedPages.key(page, libraries: libraries), store: savedPages)
    }

    /// allstarr changed a mix or has new releases. Nothing else on Home comes from those.
    func refreshNews(now: Date = .now) async {
        let requestSource = source
        await fetchTask?.value
        guard source == requestSource, !Task.isCancelled else { return }
        let sections = wantedSections.intersection([.mixes, .releases])
        guard !sections.isEmpty else { return }
        await ask(for: sections, now: now)
    }

    func refreshAfterCurrentRequest() async {
        let requestSource = source
        await fetchTask?.value
        guard source == requestSource, !Task.isCancelled else { return }
        await refresh()
    }

    /// After the event stream comes back from a gap whose events can't be replayed, Home loads again for the mix and
    /// release news it may have missed, and for what was played elsewhere meanwhile. A section asked for moments ago is
    /// left out: the gap was all but over then.
    /// At launch the stream's first connection is such a return, and Home loaded every section twice, a second apart.
    func refreshAfterMissedEvents(now: Date = .now) async {
        let requestSource = source
        await fetchTask?.value
        guard source == requestSource, !Task.isCancelled else { return }
        let due = dueSections(after: Self.freshAfterGap, now: now)
        guard !due.isEmpty else { return }
        await ask(for: due, now: now)
    }

    /// How recent a load must be to count as already having what a gap in the event stream hid.
    static let freshAfterGap: TimeInterval = 10

    /// Puts a song that has just been played at the top of Recently played, without waiting for Home to be opened
    /// again. The list keeps its length, so the last row leaves; the next load from the server
    /// replaces it with the server's own answer.
    func notePlayed(_ track: PlayableTrack, at date: Date = .now) {
        guard source?.musicCapabilities.recentPlays == true, loadedSections.contains(.recentlyPlayed),
            var recent = feed?.recentlyPlayed, recent.first?.id != track.id
        else { return }
        let length = max(recent.count, 1)
        let known = recent.first { $0.id == track.id }?.song
        recent.removeAll { $0.id == track.id }
        let noted = RecentPlay(song: known ?? LibraryTrack(track: track), playedAt: date)
        recent.insert(noted, at: 0)
        if recent.count > length { recent.removeLast(recent.count - length) }
        notedPlay = noted
        updateFeed(recent: recent)
    }

    /// The server's recent plays with the play Home noted itself kept on top while the server doesn't list it yet.
    /// A server counts a play some seconds after the app does (its count waits for a progress report), so a list
    /// read in between came back without the song that was playing and took it off the top again.
    /// The note is dropped once the server lists that play, or after ten minutes.
    static func keeping(
        noted: RecentPlay?, in server: [RecentPlay], now: Date
    ) -> (plays: [RecentPlay], noted: RecentPlay?) {
        guard let noted, now.timeIntervalSince(noted.playedAt) < 600 else { return (server, nil) }
        func isSameSong(_ play: RecentPlay) -> Bool {
            play.id == noted.id
                || (play.song.track.title.caseInsensitiveCompare(noted.song.track.title) == .orderedSame
                    && play.song.track.artist.caseInsensitiveCompare(noted.song.track.artist) == .orderedSame)
        }
        // The server lists a play under the time it started, half a minute before Home noted it.
        if server.contains(where: { isSameSong($0) && $0.playedAt >= noted.playedAt.addingTimeInterval(-120) }) {
            return (server, nil)
        }
        var plays = server.filter { !isSameSong($0) }
        plays.insert(noted, at: 0)
        let length = max(server.count, 1)
        if plays.count > length { plays.removeLast(plays.count - length) }
        return (plays, noted)
    }

    private func updateFeed(
        mixes: [Mix]? = nil, jump: [JumpBackInItem]? = nil, recent: [RecentPlay]? = nil, albums: HomeAlbums? = nil
    ) {
        let next = HomeFeed(
            madeForYou: mixes ?? feed?.madeForYou ?? [],
            jumpBackIn: jump ?? feed?.jumpBackIn ?? [],
            recentlyPlayed: recent ?? feed?.recentlyPlayed ?? [],
            albums: albums ?? feed?.albums ?? HomeAlbums()
        )
        if next != feed { feed = next }
    }

    private func apply(
        _ update: HomeSectionUpdate, asked: Set<HomeLoadingSection>, accountID: UUID?
    ) async {
        // Read before the first wait: the saved copy is filed under the libraries this answer came from.
        let libraries = source?.musicLibraryIDs
        switch update {
        case .history(let sections):
            let updateSource = source
            let request = requestID
            if asked.contains(.jumpBackIn) {
                await apply(.jumpBackIn(sections.jumpBackIn), asked: asked, accountID: accountID)
            }
            guard source == updateSource, requestID == request, !Task.isCancelled else { return }
            if asked.contains(.recentlyPlayed) {
                await apply(.recentlyPlayed(sections.recentlyPlayed), asked: asked, accountID: accountID)
            }
        case .playNow(let mixes, let cards):
            loadingSections.remove(.playNow)
            // One half without the other still makes a row.
            guard mixes != nil || cards != nil else {
                markFailed(.playNow)
                return
            }
            if let mixes {
                storedMixes = nil
                updateFeed(mixes: mixes)
            }
            if let cards, playNow != cards { playNow = cards }
            loadedSections.insert(.playNow)
            failedSections.removeAll { $0 == .playNow }
            let isWhole = (mixes != nil || source?.makesOwnMixes != true) && (cards != nil || isForCar)
            readAt[.playNow] = isWhole ? askedAt[.playNow] : nil
            if let mixes {
                await ScreenResponseCache.save(mixes, accountID: accountID, key: "home.mixes")
                await keep(mixes, as: "home.mixes", accountID: accountID, libraries: libraries)
            }
            if let cards, let accountID {
                let key = SavedPages.key("home.play-now", libraries: libraries)
                try? await ResponseCache.shared.save(cards, accountID: accountID, key: key)
                await SavedPages.saveSnapshot(cards, accountID: accountID, key: key, store: savedPages)
            }
        case .jumpBackIn(let jump):
            loadingSections.remove(.jumpBackIn)
            guard let jump else {
                markFailed(.jumpBackIn)
                return
            }
            updateFeed(jump: jump)
            loadedSections.insert(.jumpBackIn)
            failedSections.removeAll { $0 == .jumpBackIn }
            await ScreenResponseCache.save(jump, accountID: accountID, key: "home.jump")
            await keep(jump, as: "home.jump", accountID: accountID, libraries: libraries)
        case .recentlyPlayed(let recent):
            loadingSections.remove(.recentlyPlayed)
            guard let answered = recent else {
                markFailed(.recentlyPlayed)
                return
            }
            let kept = Self.keeping(noted: notedPlay, in: answered, now: .now)
            notedPlay = kept.noted
            let recent = kept.plays
            updateFeed(recent: recent)
            loadedSections.insert(.recentlyPlayed)
            failedSections.removeAll { $0 == .recentlyPlayed }
            await ScreenResponseCache.save(recent, accountID: accountID, key: "home.recent")
            await keep(recent, as: "home.recent", accountID: accountID, libraries: libraries)
        case .recentlyAdded(let added):
            loadingSections.remove(.recentlyAdded)
            guard let added else {
                markFailed(.recentlyAdded)
                return
            }
            updateFeed(albums: HomeAlbums(recentlyAdded: added, mostPlayed: feed?.albums.mostPlayed ?? []))
            loadedSections.insert(.recentlyAdded)
            failedSections.removeAll { $0 == .recentlyAdded }
            await ScreenResponseCache.save(added, accountID: accountID, key: "home.albums.added")
            await keep(added, as: "home.albums.added", accountID: accountID, libraries: libraries)
        case .mostPlayed(let played):
            loadingSections.remove(.mostPlayed)
            guard let played else {
                markFailed(.mostPlayed)
                return
            }
            updateFeed(albums: HomeAlbums(recentlyAdded: feed?.albums.recentlyAdded ?? [], mostPlayed: played))
            loadedSections.insert(.mostPlayed)
            failedSections.removeAll { $0 == .mostPlayed }
            readAt[.mostPlayed] = askedAt[.mostPlayed]
            await ScreenResponseCache.save(played, accountID: accountID, key: "home.albums.played")
            await keep(played, as: "home.albums.played", accountID: accountID, libraries: libraries)
        case .storedMixes(let mixes):
            loadingSections.remove(.mixes)
            guard let mixes else {
                markFailed(.mixes)
                return
            }
            if storedMixes != mixes { storedMixes = mixes }
            loadedSections.insert(.mixes)
            failedSections.removeAll { $0 == .mixes }
            await ScreenResponseCache.save(mixes, accountID: accountID, key: "home.stored-mixes")
            await keep(mixes, as: "home.stored-mixes", accountID: accountID, libraries: libraries)
        case .releases(let inbox):
            loadingSections.remove(.releases)
            guard let inbox else {
                markFailed(.releases)
                return
            }
            let next = [AllstarrRelease](snapshot: inbox.releases)
            if releases != next { releases = next }
            followedArtistCount = inbox.followedArtistCount
            loadedSections.insert(.releases)
            failedSections.removeAll { $0 == .releases }
            if let accountID { try? await ResponseCache.shared.save(inbox, accountID: accountID, key: "home.releases") }
            await SavedPages.saveSnapshot(
                inbox, accountID: accountID, key: SavedPages.key("home.releases", libraries: libraries),
                store: savedPages
            )
        }
    }

    private func markFailed(_ section: HomeLoadingSection) {
        if !failedSections.contains(section) { failedSections.append(section) }
        // A failed row says so, and the next visit asks for it again instead of an hour later.
        readAt[section] = nil
    }

    /// The mix with its songs. `forPlaying` asks the server for them first: a mix is renewed under the same id, and
    /// only its page put the copy from last time right, so a play button went on playing the old songs.
    func openMix(_ mix: HomeStoredMix, forPlaying: Bool = false) async throws -> Mix? {
        guard mix.isReady else { return nil }
        // The mix tapped last is the one that opens; a tap while another still loaded did nothing.
        mixTask?.cancel()
        loadingMixID = nil
        let request = UUID()
        mixRequestID = request
        defer {
            if mixRequestID == request {
                loadingMixID = nil
                mixTask = nil
                mixRequestID = nil
            }
        }
        let requestSource = source
        guard !isOffline else {
            let saved = await SavedMixes.offline(
                mix.summary, coverURLs: mix.coverURLs, accountID: requestSource?.accountID, store: savedPages)
            guard source == requestSource, mixRequestID == request, !Task.isCancelled else { return nil }
            return saved
        }
        let cached = await SavedMixes.cached(mix.id, accountID: requestSource?.accountID)
        guard source == requestSource, mixRequestID == request, !Task.isCancelled else { return nil }
        if let cached, !forPlaying { return cached }
        guard let service else { return cached }
        // Right after launch it isn't known yet what the server offers. The page opens in its shape then and asks for
        // the songs once it is.
        guard service.readsMixes else {
            if let cached { return cached }
            guard !forPlaying else { throw SavedMixes.SongsMissing() }
            return Mix(
                id: mix.id, title: mix.summary.name, reason: mix.summary.description, tracks: [],
                coverURLs: mix.coverURLs)
        }
        loadingMixID = mix.id
        let task = Task {
            let tracks = try SavedMixes.songs(await service.mixItems(mixId: mix.id), of: mix.summary)
            try Task.checkCancellation()
            return Mix(
                id: mix.id, title: mix.summary.name, reason: mix.summary.description,
                tracks: tracks, coverURLs: mix.coverURLs
            )
        }
        mixTask = task
        do {
            let result = try await task.value
            guard source == requestSource, mixRequestID == request else { return nil }
            await SavedMixes.keep(result, accountID: requestSource?.accountID, store: savedPages)
            guard source == requestSource, mixRequestID == request else { return nil }
            return result
        } catch {
            guard source == requestSource, mixRequestID == request else { return nil }
            if let cached, !(error is CancellationError) { return cached }
            throw error
        }
    }

    nonisolated static func loadMixes(service: AllstarrService?, enabled: Bool) async -> [HomeStoredMix]? {
        guard enabled, let service else { return nil }
        guard let all = try? await service.mixes(timeZoneId: TimeZone.current.identifier) else { return nil }
        // allstarr lists every playlist of a connected service so it can be added; Home shows only the ones the
        // listener chose to show in apps (a Spotify Blend the listener never added had shown up there).
        let summaries = all.filter { $0.section != "yourServices" || $0.inApps }
        return await withTaskGroup(of: (Int, HomeStoredMix).self) { group in
            for (index, summary) in summaries.enumerated() {
                group.addTask {
                    // allstarr renders each mix's cover, so Home never reads a mix's songs just for artwork:
                    // reading every mix at once queued behind allstarr's feed gate for up to a minute.
                    var covers: [URL] = []
                    if let cover = summary.coverURL {
                        covers = [cover]
                    } else if let listed = summary.artworkURLs, !listed.isEmpty {
                        covers = Array(listed.prefix(4))
                    }
                    return (index, HomeStoredMix(summary: summary, coverURLs: covers))
                }
            }
            var results: [(Int, HomeStoredMix)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }

    private nonisolated static func loadReleases(
        service: AllstarrService?, enabled: Bool
    ) async -> (releases: [AllstarrRelease], followedArtists: [AllstarrReleaseArtist])? {
        guard enabled, let service else { return nil }
        return try? await service.releases()
    }
}
