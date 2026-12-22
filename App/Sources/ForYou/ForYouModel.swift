import Foundation
import Observation
import ServerKit
import SongbirdModels

struct ForYouSourceID: Hashable, Sendable {
    let home: HomeSourceID
    let capabilities: AllstarrCapabilities?
    let deviceID: String?
    private let authorizationFingerprint: Int?

    init(accountID: UUID?, connection: JellyfinConnection?, capabilities: AllstarrCapabilities?) {
        let home = HomeSourceID(accountID: accountID, connection: connection, capabilities: capabilities)
        self.init(
            accountID: accountID, musicConnection: connection.map(MusicAccountConnection.init),
            capabilities: capabilities, musicCapabilities: home.musicCapabilities
        )
    }

    init(
        accountID: UUID?, musicConnection connection: MusicAccountConnection?, capabilities: AllstarrCapabilities?,
        musicCapabilities: MusicServerCapabilities? = nil
    ) {
        let capabilities = connection?.isAllstarr == false ? nil : capabilities
        home = HomeSourceID(
            accountID: accountID, musicConnection: connection, capabilities: capabilities,
            musicCapabilities: musicCapabilities
        )
        self.capabilities = capabilities
        deviceID = connection?.deviceId
        authorizationFingerprint = connection?.jellyfin?.authorization.hashValue
    }

    var supportsMixes: Bool { home.isAllstarr == true && home.supportsMixes }
    var supportsReleases: Bool { home.isAllstarr == true && home.supportsReleases }
    var supportsFollow: Bool { home.isAllstarr == true && capabilities?.supports(.follow) == true }
}

extension AccountManager {
    /// The current account's For You as its pages key their loads by it.
    var currentForYouSource: ForYouSourceID {
        ForYouSourceID(
            accountID: currentAccountId, musicConnection: currentMusicConnection,
            capabilities: currentAllstarrCapabilities, musicCapabilities: currentMusicCapabilities
        )
    }
}

enum ForYouMixError: Error {
    case empty
}

private struct ForYouReleaseInbox: Sendable {
    let releases: [AllstarrRelease]
    let artists: [AllstarrReleaseArtist]
}

private struct ForYouMixSnapshot: Codable, Sendable {
    let mixes: [CachedStoredMixSummary]
    let coverURLs: [String: URL]

    init(_ mixes: [ForYouStoredMix]) {
        self.mixes = mixes.map { $0.summary.snapshot }
        coverURLs = Dictionary(
            mixes.compactMap { mix in
                mix.coverURL.map { (mix.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
    }

    var restored: [ForYouStoredMix] {
        mixes.map { ForYouStoredMix(summary: AllstarrMix(snapshot: $0), coverURL: coverURLs[$0.id]) }
    }
}

private struct ForYouReleaseSnapshot: Codable, Sendable {
    let releases: [CachedRelease]
    let artists: [CachedReleaseArtist]

    init(_ inbox: ForYouReleaseInbox) {
        releases = inbox.releases.snapshot
        artists = inbox.artists.snapshot
    }
}

/// For You's sections that keep a copy for offline.
enum ForYouSavedSection: Hashable, Sendable {
    case mixes
    case releases
}

private enum ForYouSectionUpdate: Sendable {
    case mixes([ForYouStoredMix]?)
    case releases(ForYouReleaseInbox?)
}

@MainActor
@Observable
final class ForYouModel {
    private(set) var source: ForYouSourceID?
    private(set) var mixes: [ForYouStoredMix] = []
    private(set) var releases: [AllstarrRelease] = []
    private(set) var followedArtists: [AllstarrReleaseArtist] = []
    private(set) var isLoading = true
    private(set) var mixesFailed = false
    private(set) var releasesFailed = false
    private(set) var didLoadReleases = false
    private(set) var openingMixID: String?
    private(set) var unfollowingArtistID: String?
    var unfollowError: String?
    /// True while For You is drawn from what it last saved and the server isn't asked: Offline mode, or a server
    /// that doesn't answer.
    private(set) var isOffline = false
    /// Offline, the songs of each mix whose songs are saved, by the mix's id: what says whether a mix has anything
    /// on the phone to play.
    private(set) var savedMixSongs: [String: [String]] = [:]
    /// Offline, the sections nothing was ever saved for. They keep their place, drawn as empty placeholders.
    private(set) var unsavedSections: Set<ForYouSavedSection> = []

    var isInitialLoadingMixes: Bool { isLoading && !hasPresentedMixes }
    var isInitialLoadingReleases: Bool { isLoading && !hasPresentedReleases }
    var isInitialLoadingFollowing: Bool { isLoading && !hasPresentedFollowing }

    private let includesMixes: Bool
    private let savedPages: SavedPageStore
    private var hasPresentedMixes = false
    private var hasPresentedReleases = false
    private var hasPresentedFollowing = false
    /// The sections whose contents came from the server, the cache or the saved pages, empty or not.
    private var knownSections: Set<ForYouSavedSection> = []
    private var preparedSource: ForYouSourceID?
    private var preparationID = UUID()
    private var service: AllstarrService?
    private var followSource: LibrarySourceID?
    private var requestID: UUID?
    private var mixRequestID: UUID?
    private var unfollowRequestID: UUID?
    private var releasesRevision = UUID()
    private var mixTask: Task<Mix, Error>?
    private var fetchTask: Task<Void, Never>?
    private var unfollowTask: Task<Void, Error>?
    private var isCurrentSource: @MainActor () -> Bool = { false }

    init(includesMixes: Bool = true, savedPages: SavedPageStore = .shared) {
        self.includesMixes = includesMixes
        self.savedPages = savedPages
    }

    /// Restores local sections before the tab is revealed, without starting a refresh.
    func prepare(connection: JellyfinConnection?, source: ForYouSourceID) async {
        guard !Task.isCancelled else { return }
        if self.source != source {
            let previous = self.source
            cancelActions()
            fetchTask?.cancel()
            fetchTask = nil
            requestID = nil
            preparationID = UUID()
            preparedSource = nil
            self.source = source
            service = connection.flatMap {
                $0.isAllstarr ? AllstarrService(connection: $0, capabilities: source.capabilities) : nil
            }
            followSource = LibrarySourceID(accountID: source.home.accountID, connection: connection)
            if previous == nil || previous?.home.accountID != source.home.accountID {
                mixes = []
                releases = []
                followedArtists = []
                didLoadReleases = false
                hasPresentedMixes = false
                hasPresentedReleases = false
                hasPresentedFollowing = false
                savedMixSongs = [:]
                unsavedSections = []
                knownSections = []
            }
            releasesRevision = UUID()
            mixesFailed = false
            releasesFailed = false
            isLoading = true
            unfollowError = nil
        }
        guard preparedSource != source else { return }
        let preparation = preparationID
        let accountID = source.home.accountID
        async let mixSnapshot = Self.cachedMixes(accountID: accountID, enabled: includesMixes && source.supportsMixes)
        async let releaseSnapshot = Self.cachedReleases(accountID: accountID, enabled: source.supportsReleases)
        let (cachedMixes, cachedReleases) = await (mixSnapshot, releaseSnapshot)
        guard self.source == source, preparationID == preparation, !Task.isCancelled else { return }
        if !hasPresentedMixes, let cachedMixes {
            mixes = cachedMixes
            hasPresentedMixes = true
            knownSections.insert(.mixes)
        }
        if !hasPresentedReleases, let cachedReleases {
            knownSections.insert(.releases)
            releases = cachedReleases.releases
            if let artists = cachedReleases.artists {
                followedArtists = artists
                didLoadReleases = true
                hasPresentedFollowing = true
            }
            hasPresentedReleases = true
        }
        preparedSource = source
    }

    /// `isOffline` draws For You from what it last saved and asks the server nothing (`showSaved`).
    func load(
        connection: JellyfinConnection?, source: ForYouSourceID,
        initialReleases: [AllstarrRelease]? = nil, isOffline: Bool = false,
        isCurrentSource: @escaping @MainActor () -> Bool
    ) async {
        guard !Task.isCancelled, isCurrentSource() else { return }
        self.isCurrentSource = isCurrentSource
        await prepare(connection: connection, source: source)
        guard !Task.isCancelled, isCurrentSource(), self.source == source else { return }
        if !hasPresentedReleases, source.supportsReleases, let initialReleases {
            releases = initialReleases
            hasPresentedReleases = true
            knownSections.insert(.releases)
        }
        if isOffline {
            await showSaved(source: source)
            return
        }
        if self.isOffline {
            // The server is back: every section is asked again.
            self.isOffline = false
            savedMixSongs = [:]
            unsavedSections = []
        }
        await refresh()
    }

    /// Draws For You from what its last successful loads saved and asks the server nothing: how it is shown in
    /// Offline mode and while the server doesn't answer, as Home is: the same page, with what
    /// isn't on the phone greyed. A section nothing was ever saved for keeps its place as an empty placeholder.
    private func showSaved(source: ForYouSourceID) async {
        isOffline = true
        // A load under way would only time out, or in Offline mode use data the listener switched off.
        fetchTask?.cancel()
        fetchTask = nil
        requestID = nil
        let accountID = source.home.accountID
        // The cache's copies are already shown (`prepare`); these are the ones iOS doesn't purge.
        if includesMixes, source.supportsMixes, !knownSections.contains(.mixes),
            let saved = await SavedPages.snapshot(
                ForYouMixSnapshot.self, accountID: accountID, key: "for-you.mixes", store: savedPages
            ).value
        {
            guard self.source == source, !Task.isCancelled else { return }
            mixes = saved.restored
            knownSections.insert(.mixes)
        }
        if source.supportsReleases, !knownSections.contains(.releases),
            let saved = await SavedPages.snapshot(
                ForYouReleaseSnapshot.self, accountID: accountID, key: "for-you.releases", store: savedPages
            ).value
        {
            guard self.source == source, !Task.isCancelled else { return }
            releases = [AllstarrRelease](snapshot: saved.releases)
            followedArtists = [AllstarrReleaseArtist](snapshot: saved.artists)
            didLoadReleases = true
            knownSections.insert(.releases)
        }
        #if DEBUG
        // `-SongbirdDebugForYouSaved`: made-up mixes and releases stand in for the saved page.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugForYouSaved") {
            await ForYouPreviewData.saveMixSongs(accountID: accountID, store: savedPages)
            mixes = ForYouPreviewData.mixes
            releases = ForYouPreviewData.releases
            knownSections = [.mixes, .releases]
        }
        #endif
        guard self.source == source, !Task.isCancelled else { return }
        var unsaved: Set<ForYouSavedSection> = []
        if includesMixes, source.supportsMixes, !knownSections.contains(.mixes) { unsaved.insert(.mixes) }
        if source.supportsReleases, !knownSections.contains(.releases) { unsaved.insert(.releases) }
        if unsavedSections != unsaved { unsavedSections = unsaved }
        var mixSongs: [String: [String]] = [:]
        for mix in mixes where mix.isReady {
            if let saved = await SavedMixes.mix(mix.id, accountID: accountID, store: savedPages) {
                mixSongs[mix.id] = saved.tracks.map(\.id)
            }
        }
        guard self.source == source, !Task.isCancelled else { return }
        if savedMixSongs != mixSongs { savedMixSongs = mixSongs }
        isLoading = false
        mixesFailed = false
        releasesFailed = false
        hasPresentedMixes = true
        hasPresentedReleases = true
        hasPresentedFollowing = true
    }

    func refresh() async {
        // Offline, For You is what it saved: a pull, a quiet reload or a changed cover asks the server nothing.
        guard !isOffline else { return }
        guard !Task.isCancelled, isCurrentSource(), requestID == nil, let source else { return }
        let request = UUID()
        let releasesRevision = self.releasesRevision
        requestID = request
        isLoading = true
        guard let service else {
            finishRefresh(source: source, request: request)
            return
        }
        // The model owns refreshes so switching tabs preserves both content and in-flight work.
        let task = Task {
            defer { self.finishRefresh(source: source, request: request) }
            await withTaskGroup(of: ForYouSectionUpdate.self) { group in
                if self.includesMixes, source.supportsMixes {
                    group.addTask { .mixes(await Self.loadMixes(service: service, enabled: true)) }
                }
                if source.supportsReleases {
                    group.addTask { .releases(await Self.loadReleases(service: service, enabled: true)) }
                }
                for await update in group {
                    guard !Task.isCancelled, self.isCurrentSource(), self.source == source,
                        self.requestID == request
                    else { continue }
                    switch update {
                    case .mixes(let mixes):
                        self.hasPresentedMixes = true
                        self.mixesFailed = mixes == nil
                        if let mixes {
                            self.knownSections.insert(.mixes)
                            let updated = Self.retainingOrder(self.mixes, replacingWith: mixes)
                            if self.mixes != updated { self.mixes = updated }
                            if let accountID = source.home.accountID {
                                let snapshot = ForYouMixSnapshot(self.mixes)
                                try? await ResponseCache.shared.save(
                                    snapshot, accountID: accountID, key: "for-you.mixes")
                                await SavedPages.saveSnapshot(
                                    snapshot, accountID: accountID, key: "for-you.mixes", store: self.savedPages
                                )
                                OfflineMixes.shared.keep(
                                    self.mixes, service: service, accountID: accountID, store: self.savedPages
                                )
                            }
                        }
                    case .releases(let inbox):
                        guard releasesRevision == self.releasesRevision, self.unfollowingArtistID == nil else {
                            continue
                        }
                        self.hasPresentedReleases = true
                        self.hasPresentedFollowing = true
                        self.releasesFailed = inbox == nil
                        if let inbox {
                            self.knownSections.insert(.releases)
                            // Newest first, as in the whole list: kept in the order shown before, a release from
                            // today joined at the far end of the shelf.
                            let updated = ForYouFormatting.newestFirst(inbox.releases, timeZone: .current)
                            if self.releases != updated { self.releases = updated }
                            if self.followedArtists != inbox.artists { self.followedArtists = inbox.artists }
                            self.didLoadReleases = true
                            if let accountID = source.home.accountID {
                                let snapshot = ForYouReleaseSnapshot(
                                    ForYouReleaseInbox(
                                        releases: self.releases, artists: self.followedArtists
                                    ))
                                try? await ResponseCache.shared.save(
                                    snapshot, accountID: accountID, key: "for-you.releases")
                                await SavedPages.saveSnapshot(
                                    snapshot, accountID: accountID, key: "for-you.releases", store: self.savedPages
                                )
                            }
                        }
                    }
                }
            }
        }
        fetchTask = task
        await task.value
    }

    /// Applies library changes after an existing refresh so their request cannot be dropped.
    func refreshAfterCurrentRequest() async {
        let requestSource = source
        await fetchTask?.value
        guard !Task.isCancelled, source == requestSource else { return }
        await refresh()
    }

    private func finishRefresh(source: ForYouSourceID, request: UUID) {
        guard self.source == source, requestID == request else { return }
        requestID = nil
        fetchTask = nil
        isLoading = false
        if includesMixes, source.supportsMixes { hasPresentedMixes = true }
        if source.supportsReleases {
            hasPresentedReleases = true
            hasPresentedFollowing = true
        }
    }

    func openMix(_ mix: ForYouStoredMix) async throws -> Mix? {
        guard !Task.isCancelled, isCurrentSource(), source?.supportsMixes == true, mix.isReady else { return nil }
        // The mix tapped last is the one that opens; a tap while another still loaded did nothing.
        mixTask?.cancel()
        openingMixID = nil
        let request = UUID()
        mixRequestID = request
        if isOffline {
            // The page opens with the songs saved for the mix, or in its shape with none (a
            // greyed tile opens).
            let requestSource = source
            let saved = await SavedMixes.offline(
                mix.summary, coverURLs: [mix.coverURL].compactMap { $0 }, accountID: requestSource?.home.accountID,
                store: savedPages)
            guard !Task.isCancelled, isCurrentSource(), source == requestSource, mixRequestID == request else {
                return nil
            }
            return saved
        }
        guard let service else { return nil }
        let requestSource = source
        openingMixID = mix.id
        let task = Task {
            let tracks = try await service.mixItems(mixId: mix.id)
            try Task.checkCancellation()
            guard !tracks.isEmpty else { throw ForYouMixError.empty }
            var seen = Set<URL>()
            let covers =
                mix.coverURL.map { [$0] }
                ?? Array(tracks.compactMap(\.artworkURL).filter { seen.insert($0).inserted }.prefix(4))
            return Mix(
                id: mix.id, title: mix.summary.name, reason: mix.summary.description,
                tracks: tracks, coverURLs: covers
            )
        }
        mixTask = task
        defer {
            if mixRequestID == request {
                mixRequestID = nil
                openingMixID = nil
                mixTask = nil
            }
        }
        do {
            let mix = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled, isCurrentSource(), source == requestSource,
                mixRequestID == request
            else { return nil }
            await SavedMixes.keep(mix, accountID: requestSource?.home.accountID, store: savedPages)
            return mix
        } catch {
            guard !Task.isCancelled, isCurrentSource(), source == requestSource,
                mixRequestID == request
            else { return nil }
            throw error
        }
    }

    func unfollow(_ artist: AllstarrReleaseArtist) async {
        guard !Task.isCancelled, isCurrentSource(), source?.supportsFollow == true,
            source?.supportsReleases == true, let id = artist.artistId, !id.isEmpty,
            unfollowingArtistID == nil, let followSource
        else { return }
        // With no server found yet there is no service: the unfollow is then kept on the phone and sent later.
        let service = service
        let requestSource = source
        let request = UUID()
        unfollowRequestID = request
        releasesRevision = UUID()
        unfollowingArtistID = id
        unfollowError = nil
        let task = Task {
            try await ArtistFollowStore.shared.unfollow(
                ArtistSummary(id: id, name: artist.name), source: followSource, service: service
            )
            try Task.checkCancellation()
        }
        unfollowTask = task
        defer {
            if unfollowRequestID == request {
                releasesRevision = UUID()
                unfollowRequestID = nil
                unfollowingArtistID = nil
                unfollowTask = nil
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled, isCurrentSource(), source == requestSource,
                unfollowRequestID == request
            else { return }
            followedArtists.removeAll { $0.artistId == id }
            releases.removeAll { $0.artist.artistId == id }
            if let accountID = requestSource?.home.accountID {
                let snapshot = ForYouReleaseSnapshot(ForYouReleaseInbox(releases: releases, artists: followedArtists))
                try? await ResponseCache.shared.save(snapshot, accountID: accountID, key: "for-you.releases")
                // The copy shown offline too, or the artist was back once the server couldn't be reached.
                await SavedPages.saveSnapshot(
                    snapshot, accountID: accountID, key: "for-you.releases", store: savedPages)
            }
        } catch {
            guard !Task.isCancelled, isCurrentSource(), source == requestSource,
                unfollowRequestID == request, !(error is CancellationError)
            else { return }
            unfollowError = String(
                localized: "Couldn't unfollow \(MediaTitleFormatting.artist(artist.name)). Try again.")
        }
    }

    func cancelActions() {
        mixTask?.cancel()
        mixTask = nil
        mixRequestID = nil
        openingMixID = nil
        unfollowTask?.cancel()
        unfollowTask = nil
        unfollowRequestID = nil
        unfollowingArtistID = nil
    }

    private nonisolated static func retainingOrder<Item: Identifiable>(
        _ previous: [Item], replacingWith latest: [Item]
    ) -> [Item] {
        let byID = Dictionary(latest.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let previousIDs = Set(previous.map(\.id))
        return previous.compactMap { byID[$0.id] } + latest.filter { !previousIDs.contains($0.id) }
    }

    private nonisolated static func cachedMixes(accountID: UUID?, enabled: Bool) async -> [ForYouStoredMix]? {
        guard enabled, let accountID else { return nil }
        if let snapshot = await ResponseCache.shared.load(
            ForYouMixSnapshot.self, accountID: accountID, key: "for-you.mixes")
        {
            return snapshot.restored
        }
        // Existing Home snapshots also make the first visit to For You immediately useful.
        guard
            let mixes = await ScreenResponseCache.load(
                [HomeStoredMix].self, accountID: accountID, key: "home.stored-mixes")
        else { return nil }
        return mixes.map { ForYouStoredMix(summary: $0.summary, coverURL: $0.coverURLs.first) }
    }

    private nonisolated static func cachedReleases(
        accountID: UUID?, enabled: Bool
    ) async -> (releases: [AllstarrRelease], artists: [AllstarrReleaseArtist]?)? {
        guard enabled, let accountID else { return nil }
        if let snapshot = await ResponseCache.shared.load(
            ForYouReleaseSnapshot.self, accountID: accountID, key: "for-you.releases")
        {
            return ([AllstarrRelease](snapshot: snapshot.releases), [AllstarrReleaseArtist](snapshot: snapshot.artists))
        }
        guard
            let snapshot = await ResponseCache.shared.load(
                HomeReleasesSnapshot.self, accountID: accountID, key: "home.releases")
        else { return nil }
        return ([AllstarrRelease](snapshot: snapshot.releases), nil)
    }

    private nonisolated static func loadMixes(
        service: AllstarrService, enabled: Bool
    ) async -> [ForYouStoredMix]? {
        guard enabled else { return nil }
        do {
            let summaries = try await service.mixes(timeZoneId: TimeZone.current.identifier)
            var mixes: [ForYouStoredMix] = []
            for summary in summaries {
                try Task.checkCancellation()
                // The list's own cover address carries a version (`?v=`), so a cover kept on the phone stays valid until
                // the mix changes and allstarr hands out a new address.
                mixes.append(ForYouStoredMix(summary: summary, coverURL: summary.coverURL))
            }
            return mixes
        } catch {
            return nil
        }
    }

    private nonisolated static func loadReleases(
        service: AllstarrService, enabled: Bool
    ) async -> ForYouReleaseInbox? {
        guard enabled else { return nil }
        do {
            let inbox = try await service.releases()
            try Task.checkCancellation()
            return ForYouReleaseInbox(releases: inbox.releases, artists: inbox.followedArtists)
        } catch {
            return nil
        }
    }
}
