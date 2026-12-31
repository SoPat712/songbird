import AppIntents
import CryptoKit
import DesignSystem
import Foundation
import ImageIO
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import UniformTypeIdentifiers
import WidgetKit

/// Publishes credential-free widget state; disk access and image decoding stay off the main actor.
@MainActor
final class WidgetSnapshotWriter {
    private let accounts: AccountManager
    private let player: PlayerController
    private let pins: PinnedPlaylists
    private let store = WidgetSnapshotStore()
    private var sourceID: UUID?
    private var sourceURL: URL?
    private var recent: [WidgetSnapshot.Item] = []
    private var artwork: [String: URL] = [:]
    private var playlistArtwork: [String: [URL]] = [:]
    /// The first playlists of a server that keeps no pins, once loaded.
    private var unpinnedPlaylists: [PlaylistSummary]?
    /// What the playlist widget last showed for this account, until its playlists are known again.
    private var savedPlaylists: [WidgetSnapshot.Item] = []
    private var heroPlaylistID: String?
    private var heroTask: Task<Void, Never>?
    private var playbackAnchor: WidgetSnapshot.NowPlaying?
    private var lastTrackID: String?
    private var lastContextID: String?
    private var observedContext: QueueContext?
    private var pendingWrite: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var resyncTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var lastWrite = ContinuousClock.now - .seconds(1)
    private var revision = 0
    private var dirty = false
    private var isRestoring = false
    /// "5 songs" for each number asked for so far. Finding a number's word form takes the system several
    /// milliseconds, and six playlists asked for it at every play, pause and skip, on the main thread.
    private var songCounts: [Int: String] = [:]

    init(accounts: AccountManager, player: PlayerController, pins: PinnedPlaylists) {
        self.accounts = accounts
        self.player = player
        self.pins = pins
        observe()
        observeQueueContext()
    }

    /// Coalesces intent and observation changes with the same one-second write limit.
    func update() {
        guard accounts.isLoaded, !isRestoring else { return }
        dirty = true
        guard pendingWrite == nil else { return }
        pendingWrite = Task { [weak self] in
            guard let self else { return }
            while self.dirty {
                let remaining = self.lastWrite.duration(to: .now)
                if remaining < .seconds(1) {
                    do { try await Task.sleep(for: .seconds(1) - remaining) } catch { return }
                }
                self.dirty = false
                await self.prepareSongCounts(self.shownPlaylists.prefix(6).map(\.songCount))
                guard !self.isRestoring else { break }
                self.updatePlaybackAnchor()
                self.recordPlayback()
                let version = self.revision
                let draft = self.snapshot()
                let changed = await self.store.publish(draft, revision: version)
                self.lastWrite = .now
                for kind in changed { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
                if changed.contains(WidgetSnapshot.nowPlayingKind) {
                    ControlCenter.shared.reloadControls(ofKind: WidgetSnapshot.controlKind)
                }
                self.cacheArtwork()
            }
            self.pendingWrite = nil
        }
    }

    /// Finishes an already requested publication before an intent returns.
    func flush() async {
        update()
        await pendingWrite?.value
    }

    /// Clears shared account data before the account and its credentials are removed.
    func prepareForSignOut(_ accountID: UUID) async throws {
        if accounts.currentAccountId == accountID || sourceID == accountID {
            revision += 1
            isRestoring = true
            dirty = false
            refreshTask?.cancel()
            artworkTask?.cancel()
            heroTask?.cancel()
        }
        defer {
            WidgetCenter.shared.reloadAllTimelines()
            ControlCenter.shared.reloadControls(ofKind: WidgetSnapshot.controlKind)
        }
        try await store.clear(accountID: accountID, revision: revision)
    }

    private func observe() {
        withObservationTracking {
            _ = accounts.currentAccountId
            _ = accounts.currentMusicConnection?.baseURL
            _ = accounts.isLoaded
            _ = accounts.pendingSignOuts
            _ = pins.playlists
            _ = player.currentTrack
            _ = player.playbackID
            _ = player.seekRevision
            _ = player.isPlaying
            _ = player.status
            _ = player.duration
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        let accountID = accounts.currentAccountId.flatMap {
            accounts.pendingSignOuts.contains($0) ? nil : $0
        }
        let address = accounts.currentMusicConnection?.baseURL
        if sourceID != accountID || sourceURL != address {
            sourceID = accountID
            sourceURL = address
            revision += 1
            isRestoring = true
            recent = []
            artwork = [:]
            playlistArtwork = [:]
            unpinnedPlaylists = nil
            savedPlaylists = []
            heroPlaylistID = nil
            heroTask?.cancel()
            playbackAnchor = nil
            lastTrackID = nil
            lastContextID = nil
            refreshTask?.cancel()
            artworkTask?.cancel()
            artworkTask = nil
            pins.use(accounts)
            let version = revision
            // Long enough for Home's first load on a slow line, whose shelves the widgets then reuse.
            let refreshDeadline = ContinuousClock.now.advanced(by: .seconds(10))
            refreshTask = Task { [weak self] in
                guard let self else { return }
                await self.store.setRevision(version)
                let saved = await self.store.read(accountID: accountID)
                guard self.revision == version, !Task.isCancelled else { return }
                if accountID == nil {
                    try? await self.store.clear(accountID: nil, revision: version)
                    WidgetCenter.shared.reloadAllTimelines()
                    ControlCenter.shared.reloadControls(ofKind: WidgetSnapshot.controlKind)
                }
                guard self.revision == version, !Task.isCancelled else { return }
                if let saved, saved.accountID == accountID {
                    var seen: Set<String> = []
                    self.recent = Array(
                        (self.recent + saved.recentlyPlayed).filter {
                            seen.insert("\($0.kind.rawValue):\($0.id)").inserted
                        }.prefix(8))
                    self.savedPlaylists = saved.pinnedPlaylists
                }
                self.isRestoring = false
                self.update()
                await HomeFirstLoad.shared.wait(accountID: accountID, address: address, until: refreshDeadline)
                guard self.revision == version, !Task.isCancelled else { return }
                await PlaylistPinStore.sharingRefreshes { await self.pins.refresh() }
                while !Task.isCancelled, self.revision == version {
                    await self.refreshUnpinnedPlaylists(revision: version)
                    await self.refreshRecent(revision: version)
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                }
            }
        }
        updateResync()
        updateHeroArtwork()
        recordPlayback()
        update()
    }

    private func observeQueueContext() {
        let context = withObservationTracking {
            player.queue.context
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeQueueContext() }
        }
        // Appending pages changes the queue without changing any collection shown by widgets.
        guard context != observedContext else { return }
        observedContext = context
        recordPlayback()
        update()
    }

    private func updatePlaybackAnchor() {
        guard let track = player.currentTrack else {
            playbackAnchor = nil
            return
        }
        let isPlaying = player.status == .playing
        if isPlaying || playbackAnchor?.id != track.id || playbackAnchor?.progress != player.position
            || playbackAnchor?.isPlaying != isPlaying || playbackAnchor?.duration != (player.duration ?? track.duration)
        {
            playbackAnchor = .init(
                id: track.id, title: track.title, artist: track.artist,
                albumID: track.albumId, isPlaying: isPlaying,
                progress: player.position, duration: player.duration ?? track.duration)
        }
        playbackAnchor?.title = track.title
        playbackAnchor?.artist = track.artist
    }

    private func updateResync() {
        guard player.status == .playing else {
            resyncTask?.cancel()
            resyncTask = nil
            return
        }
        guard resyncTask == nil else { return }
        resyncTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.player.status == .playing else { return }
                self.update()
            }
        }
    }

    /// The playlists the widget shows: the pinned ones, or the first of a server that has no place to keep pins,
    /// where the widget would otherwise stay empty.
    private var shownPlaylists: [PlaylistSummary] {
        accounts.musicFeatures.showsPlaylistPins ? pins.playlists : unpinnedPlaylists ?? []
    }

    private func refreshUnpinnedPlaylists(revision version: Int) async {
        guard !accounts.musicFeatures.showsPlaylistPins, let connection = accounts.currentMusicConnection,
            let playlists = try? await connection.musicLibrary.playlists(),
            revision == version, !Task.isCancelled
        else { return }
        unpinnedPlaylists = Array(playlists.prefix(6))
        updateHeroArtwork()
        update()
    }

    private func updateHeroArtwork() {
        let playlist = shownPlaylists.first
        let id = playlist?.id
        guard heroPlaylistID != id else { return }
        heroPlaylistID = id
        heroTask?.cancel()
        guard let id, let connection = accounts.currentMusicConnection else { return }
        // A Subsonic server, which has no pins, sends a playlist whole. One with thousands of songs is megabytes at
        // every launch for four covers, so the widget shows the playlist's own cover instead.
        if !accounts.musicFeatures.showsPlaylistPins, let playlist, playlist.songCount > 500 { return }
        let version = revision
        heroTask = Task { [weak self] in
            do {
                let detail = try await connection.musicLibrary.playlist(id: id, entryLimit: 200)
                guard let self, !Task.isCancelled, self.revision == version, self.heroPlaylistID == id else { return }
                var seen: Set<URL> = []
                self.playlistArtwork[id] = Array(
                    detail.entries.compactMap(\.song.track.artworkURL).filter {
                        seen.insert($0).inserted
                    }.prefix(4))
                self.update()
            } catch {
                // The playlist's own cover remains available when its songs cannot be loaded.
            }
        }
    }

    private func recordPlayback() {
        guard sourceID != nil, let track = player.currentTrack else { return }
        if lastTrackID != track.id, let id = track.albumId {
            prepend(
                WidgetSnapshot.Item(
                    id: id, title: track.album ?? track.title,
                    subtitle: track.artist, kind: .album,
                    artworkFile: imageFile(track.artworkURL)))
        }
        let context = player.queue.context
        if context?.kind == .playlist, let id = context?.id,
            lastContextID != id, let title = context?.title
        {
            let playlist = shownPlaylists.first { $0.id == id }
            prepend(
                WidgetSnapshot.Item(
                    // The queue's title may also name a genre chosen among the playlist's songs.
                    id: id, title: playlist?.name ?? title,
                    subtitle: playlist.map { songCount($0.songCount) } ?? String(localized: "Playlist"),
                    kind: .playlist, artworkFile: imageFile(playlist?.artworkURL ?? track.artworkURL)))
        }
        lastTrackID = track.id
        lastContextID = context?.id
    }

    private func prepend(_ item: WidgetSnapshot.Item) {
        recent.removeAll { $0.id == item.id && $0.kind == item.kind }
        recent.insert(item, at: 0)
        recent = Array(recent.prefix(8))
    }

    private func refreshRecent(revision version: Int) async {
        guard let connection = accounts.currentMusicConnection else { return }
        do {
            // What Home loaded moments ago is what the server would say again.
            let sections: (jumpBackIn: [JumpBackInItem], recentlyPlayed: [RecentPlay])
            if let shown = HomeFirstLoad.shared.recentShelves(
                accountID: sourceID, address: sourceURL, within: .seconds(60))
            {
                sections = shown
            } else {
                sections = try await connection.musicLibrary.widgetRecentSections()
            }
            await prepareSongCounts(
                sections.jumpBackIn.compactMap {
                    if case .playlist(let playlist, _) = $0 { playlist.songCount } else { nil }
                })
            guard revision == version, !Task.isCancelled else { return }
            var items: [WidgetSnapshot.Item] = []
            for item in sections.jumpBackIn {
                switch item {
                case .album(let album, _):
                    items.append(
                        .init(
                            id: album.id, title: album.title, subtitle: album.artist,
                            kind: .album, artworkFile: imageFile(album.artworkURL)))
                case .playlist(let playlist, _):
                    items.append(
                        .init(
                            id: playlist.id, title: playlist.name,
                            subtitle: songCount(playlist.songCount),
                            kind: .playlist, artworkFile: imageFile(playlist.artworkURL)))
                case .artist: break
                }
            }
            for play in sections.recentlyPlayed {
                let track = play.song.track
                guard let id = track.albumId else { continue }
                items.append(
                    .init(
                        id: id, title: track.album ?? track.title, subtitle: track.artist,
                        kind: .album, artworkFile: imageFile(track.artworkURL)))
            }
            var seen: Set<String> = []
            recent = Array((items + recent).filter { seen.insert("\($0.kind.rawValue):\($0.id)").inserted }.prefix(8))
            update()
        } catch {
            // Keep the account's last successful collections when its server is offline.
        }
    }

    private func songCount(_ count: Int) -> String {
        if let known = songCounts[count] { return known }
        let text = Self.songCountText(count)
        songCounts[count] = text
        return text
    }

    /// Works out the numbers `songCount` doesn't know yet, off the main thread.
    private func prepareSongCounts(_ counts: [Int]) async {
        let missing = Set(counts).subtracting(songCounts.keys)
        guard !missing.isEmpty else { return }
        let made = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: missing.map { ($0, Self.songCountText($0)) })
        }.value
        songCounts.merge(made) { $1 }
    }

    private nonisolated static func songCountText(_ count: Int) -> String {
        String(AttributedString(localized: "^[\(count) song](inflect: true)").characters)
    }

    private func imageFile(_ url: URL?) -> String? {
        guard let url, let sourceID else { return nil }
        // A Subsonic cover's address is signed anew at each launch; named after it, every cover was a new file.
        let identity = ArtworkCacheIdentity.url(for: url).absoluteString
        let digest = SHA256.hash(data: Data("\(sourceID.uuidString):\(identity)".utf8))
        let file = "widget-artwork/" + digest.map { String(format: "%02x", $0) }.joined() + ".jpg"
        artwork[file] = url
        return file
    }

    private func snapshot() -> WidgetSnapshot {
        guard let sourceID, sourceID == accounts.currentAccountId,
            !accounts.pendingSignOuts.contains(sourceID)
        else { return WidgetSnapshot() }
        let now = Date.now
        var playing = playbackAnchor
        playing?.artworkFile = imageFile(player.currentTrack?.artworkURL)
        var playlists = shownPlaylists.prefix(6).map { playlist in
            WidgetSnapshot.Item(
                id: playlist.id, title: playlist.name,
                subtitle: songCount(playlist.songCount),
                kind: .playlist, artworkFile: imageFile(playlist.artworkURL),
                artworkFiles: (playlistArtwork[playlist.id] ?? []).compactMap { imageFile($0) })
        }
        if !accounts.musicFeatures.showsPlaylistPins, unpinnedPlaylists == nil { playlists = savedPlaylists }
        let snapshot = WidgetSnapshot(
            updatedAt: now, accountID: sourceID, nowPlaying: playing,
            recentlyPlayed: recent, pinnedPlaylists: playlists)
        let files = Set(
            recent.compactMap(\.artworkFile) + playlists.compactMap(\.artworkFile)
                + playlists.flatMap(\.artworkFiles) + [playing?.artworkFile].compactMap { $0 })
        artwork = artwork.filter { files.contains($0.key) }
        return snapshot
    }

    private func cacheArtwork() {
        guard artworkTask == nil, let connection = accounts.currentMusicConnection else { return }
        let images = artwork
        let version = revision
        artworkTask = Task { [weak self] in
            guard let self else { return }
            let changed = await self.store.cache(images, connection: connection, revision: version)
            guard self.revision == version else { return }
            self.artworkTask = nil
            if changed || self.artwork != images { self.update() }
        }
    }
}

private actor WidgetSnapshotStore {
    private var revision = 0
    private var previous: WidgetSnapshot?
    private var failures: [String: Date] = [:]
    /// Covers left behind by an earlier launch were looked for once.
    private var hasTidied = false
    private let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID)

    func setRevision(_ value: Int) { revision = max(revision, value) }

    func read(accountID: UUID?) -> WidgetSnapshot? {
        guard let container else { return nil }
        let shared = read(at: container.appendingPathComponent(WidgetSnapshot.snapshotFileName))
        // Preserve the shared manifest when upgrading from the single-account cache.
        if let shared { try? saveHistory(shared, container: container) }
        guard let accountID else { return nil }
        let saved = read(at: historyURL(accountID: accountID, container: container))
        if saved?.accountID == accountID { return saved }
        return shared?.accountID == accountID ? shared : nil
    }

    func publish(_ draft: WidgetSnapshot, revision version: Int) -> Set<String> {
        guard version >= revision, let container else { return [] }
        revision = version
        var snapshot = draft
        func existing(_ file: String?) -> String? {
            file.flatMap {
                FileManager.default.fileExists(atPath: container.appendingPathComponent($0).path(percentEncoded: false))
                    ? $0 : nil
            }
        }
        let nowPlayingArtwork = existing(snapshot.nowPlaying?.artworkFile)
        snapshot.nowPlaying?.artworkFile = nowPlayingArtwork
        snapshot.recentlyPlayed = snapshot.recentlyPlayed.map { item in
            var item = item
            item.artworkFile = existing(item.artworkFile)
            return item
        }
        snapshot.pinnedPlaylists = snapshot.pinnedPlaylists.map { item in
            var item = item
            item.artworkFile = existing(item.artworkFile)
            item.artworkFiles = item.artworkFiles.compactMap { existing($0) }
            return item
        }
        do {
            let data = try JSONEncoder().encode(snapshot)
            try saveHistory(snapshot, container: container)
            try data.write(
                to: container.appendingPathComponent(WidgetSnapshot.snapshotFileName),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var changed: Set<String> = []
            if previous == nil || previous?.nowPlaying != snapshot.nowPlaying
                || previous?.accountID != snapshot.accountID
            {
                changed.insert(WidgetSnapshot.nowPlayingKind)
            }
            if previous == nil || previous?.recentlyPlayed != snapshot.recentlyPlayed
                || previous?.accountID != snapshot.accountID
            {
                changed.insert(WidgetSnapshot.recentlyPlayedKind)
            }
            if previous == nil || previous?.pinnedPlaylists != snapshot.pinnedPlaylists
                || previous?.accountID != snapshot.accountID
            {
                changed.insert(WidgetSnapshot.playlistsKind)
            }
            previous = snapshot
            return changed
        } catch { return [] }
    }

    func clear(accountID: UUID?, revision version: Int) throws {
        guard let container else { return }
        // A newer observation must not skip cleanup that sign-out is awaiting.
        revision = max(revision, version)
        let destination = container.appendingPathComponent(WidgetSnapshot.snapshotFileName)
        let empty = WidgetSnapshot()
        do {
            try JSONEncoder().encode(empty).write(
                to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            try removeFile(at: destination)
        }
        previous = empty
        if let accountID { try removeHistory(accountID: accountID) }
    }

    private func removeHistory(accountID: UUID) throws {
        guard let container else { return }
        try removeFile(at: historyURL(accountID: accountID, container: container))
    }

    private func removeFile(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
        }
    }

    private func read(at url: URL) -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    private func historyURL(accountID: UUID, container: URL) -> URL {
        container.appendingPathComponent("widget-history", isDirectory: true)
            .appendingPathComponent(accountID.uuidString + ".json")
    }

    private func saveHistory(_ snapshot: WidgetSnapshot, container: URL) throws {
        guard let accountID = snapshot.accountID else { return }
        let destination = historyURL(accountID: accountID, container: container)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(
            to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func cache(_ images: [String: URL], connection: MusicAccountConnection, revision version: Int) async -> Bool {
        guard let container, revision == version else { return false }
        var changed = false
        for (file, url) in images {
            guard !Task.isCancelled, revision == version else { return changed }
            let destination = container.appendingPathComponent(file)
            guard !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)),
                failures[file].map({ Date.now.timeIntervalSince($0) >= 300 }) ?? true
            else { continue }
            guard url.scheme == connection.baseURL.scheme, url.host == connection.baseURL.host,
                url.port == connection.baseURL.port
            else { continue }
            do {
                var request = URLRequest(url: url, timeoutInterval: 15)
                for (name, value) in connection.headers { request.setValue(value, forHTTPHeaderField: name) }
                // Through the account's policy, so a redirect to another host can't take its headers along.
                let (data, response) = try await connection.securityPolicy.data(for: request, session: .shared)
                try Task.checkCancellation()
                guard revision == version else { return changed }
                guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                    let jpeg = Self.jpeg(data)
                else { throw URLError(.cannotDecodeContentData) }
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try jpeg.write(
                    to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                failures[file] = nil
                changed = true
            } catch {
                failures[file] = .now
            }
        }
        // Only a new cover can make an old one superfluous. This ran on every pass, once a minute and at every change
        // while music plays, and reads each account's history.
        if changed || !hasTidied {
            hasTidied = true
            removeOldArtwork(container: container)
        }
        return changed
    }

    private static func jpeg(_ data: Data) -> Data? {
        guard
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 300,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
        else { return nil }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
    }

    private func removeOldArtwork(container: URL) {
        let directory = container.appendingPathComponent("widget-artwork")
        guard
            let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let histories =
            (try? FileManager.default.contentsOfDirectory(
                at: container.appendingPathComponent("widget-history", isDirectory: true),
                includingPropertiesForKeys: nil
            )) ?? []
        let snapshots = histories.compactMap { read(at: $0) } + [previous].compactMap { $0 }
        let referenced = Set(
            snapshots.flatMap {
                $0.recentlyPlayed.compactMap(\.artworkFile) + $0.pinnedPlaylists.compactMap(\.artworkFile)
                    + $0.pinnedPlaylists.flatMap(\.artworkFiles) + [$0.nowPlaying?.artworkFile].compactMap { $0 }
            })
        for file in files where !referenced.contains("widget-artwork/\(file.lastPathComponent)") {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                Date.now.timeIntervalSince(date) > 86_400
            {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
