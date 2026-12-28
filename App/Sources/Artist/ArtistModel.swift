import Foundation
import Observation
import ServerKit
import SongbirdModels

@MainActor
@Observable
final class ArtistModel {
    private(set) var detail: ArtistDetail?
    private(set) var latestReleaseDetail: AlbumDetail?
    private(set) var isLoading = true
    private(set) var hasError = false
    /// The page failed because its streaming service didn't answer, not because of the listener's connection.
    private(set) var serviceDidNotAnswer = false
    private(set) var isPreparingPlayback = false
    private(set) var isSavingFavorite = false
    var actionError: String?
    private var library: (any MusicLibraryClient)?
    private var albums: [String: AlbumDetail] = [:]
    private var cacheAccountID: UUID?
    private var cacheItemID: String?
    /// The one service the page is about, whose albums are kept apart from those of the artist's whole page.
    private var place: ArtistAtService?
    private var pageKey: String {
        "artist:\(cacheItemID ?? "")" + (place.map { ":only:\($0.provider.id)" } ?? "")
    }
    private var generation = UUID()
    /// The songs being asked for by Play or Shuffle. A reload of the same page, as when the server's address
    /// changes, leaves it be.
    private var playbackRequest: UUID?

    func clear() {
        generation = UUID()
        library = nil
        detail = nil
        latestReleaseDetail = nil
        albums = [:]
        isLoading = true
        hasError = false
        serviceDidNotAnswer = false
        playbackRequest = nil
        isPreparingPlayback = false
        isSavingFavorite = false
        actionError = nil
    }

    /// `isOffline` draws the page from what the phone kept and asks the server nothing: the page as it was last
    /// loaded or, failing that, `fromPhone`, the artist's songs on this iPhone.
    func load(
        id: String, at place: ArtistAtService? = nil, connection: MusicAccountConnection?, accountID: UUID?,
        isOffline: Bool = false, fromPhone: ArtistDetail? = nil
    ) async {
        if cacheAccountID != accountID || cacheItemID != id {
            clear()
        } else {
            generation = UUID()
            hasError = false
            serviceDidNotAnswer = false
            isLoading = true
        }
        cacheAccountID = accountID
        cacheItemID = id
        self.place = place
        isSavingFavorite = false
        actionError = nil
        let request = generation
        if detail == nil {
            let cached = await ScreenResponseCache.load(ArtistDetail.self, accountID: accountID, key: pageKey)
            guard generation == request, !Task.isCancelled else { return }
            detail = cached
        }
        if detail == nil, isOffline {
            let saved = await SavedPages.page(ArtistDetail.self, accountID: accountID, key: pageKey).value
            guard generation == request, !Task.isCancelled else { return }
            detail = saved ?? fromPhone
        }
        defer {
            if generation == request { isLoading = false }
        }
        if let release = detail?.latestRelease, latestReleaseDetail?.id != release.id,
            let cached = await ScreenResponseCache.load(
                AlbumDetail.self, accountID: accountID, key: "album:\(release.id)")
        {
            guard generation == request, !Task.isCancelled else { return }
            latestReleaseDetail = cached
            albums[release.id] = cached
        }
        guard generation == request, !Task.isCancelled else { return }
        guard !isOffline else {
            hasError = detail == nil
            return
        }
        guard let connection else {
            hasError = true
            return
        }
        let library = connection.musicLibrary
        self.library = library
        do {
            let answer = try await library.artist(id: id)
            let loaded = place?.only(answer) ?? answer
            try Task.checkCancellation()
            guard generation == request else { return }
            if latestReleaseDetail?.id != loaded.latestRelease?.id { latestReleaseDetail = nil }
            if detail != loaded { detail = loaded }
            isLoading = false
            await ScreenResponseCache.save(loaded, accountID: accountID, key: pageKey)
            await SavedPages.save(loaded, accountID: accountID, key: pageKey)
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            hasError = detail == nil
            serviceDidNotAnswer = hasError && ServiceFailure.isTheServices(error, itemID: id)
            return
        }

        guard generation == request, !Task.isCancelled else { return }
        // Album summaries omit the release date and song count shown on the release card.
        if let release = detail?.latestRelease {
            do {
                let cached = await ScreenResponseCache.load(
                    AlbumDetail.self, accountID: accountID, key: "album:\(release.id)")
                guard generation == request, !Task.isCancelled else { return }
                if let cached { latestReleaseDetail = cached }
                let loaded = try await library.album(id: release.id)
                try Task.checkCancellation()
                guard generation == request else { return }
                latestReleaseDetail = loaded
                albums[release.id] = loaded
                await ScreenResponseCache.save(loaded, accountID: accountID, key: "album:\(release.id)")
            } catch {
                // The artist page can still show the summary's release year without enrichment.
            }
        }
    }

    func playbackPage() async -> (tracks: [PlayableTrack], library: any MusicLibraryClient, offset: Int, total: Int)? {
        guard !isPreparingPlayback, let detail, let library else { return nil }
        let request = UUID()
        playbackRequest = request
        isPreparingPlayback = true
        actionError = nil
        defer {
            if playbackRequest == request {
                playbackRequest = nil
                isPreparingPlayback = false
            }
        }
        do {
            try Task.checkCancellation()
            let page = try await library.artistSongs(id: detail.summary.id, startIndex: 0, limit: 200)
            try Task.checkCancellation()
            guard playbackRequest == request else { return nil }
            var seen: Set<String> = []
            let uniqueTracks = page.songs.map(\.track).filter { seen.insert($0.id).inserted }
            guard !uniqueTracks.isEmpty else {
                actionError = String(localized: "No songs are available for this artist.")
                return nil
            }
            return (uniqueTracks, library, page.songs.count, page.total)
        } catch {
            guard playbackRequest == request, !Task.isCancelled else { return nil }
            actionError = String(localized: "Couldn't load the artist's songs. Try again.")
            return nil
        }
    }

    /// With no server to ask the star is kept on the phone and sent when it answers again (`KeptLibraryWrites`),
    /// as a song's and an album's are.
    func toggleFavorite() async {
        guard !isLoading, !isSavingFavorite, let detail else { return }
        let request = generation
        let favorite = !detail.isFavorite
        let id = detail.summary.id
        let accountID = cacheAccountID
        isSavingFavorite = true
        actionError = nil
        defer {
            if generation == request { isSavingFavorite = false }
        }
        do {
            guard let library else { throw URLError(.notConnectedToInternet) }
            try await library.setFavorite(favorite, itemId: id, kind: .artist)
            if let accountID { await KeptLibraryWrites.shared.forget(.artist, itemId: id, accountId: accountID) }
            try Task.checkCancellation()
            guard generation == request else { return }
            await showFavorite(favorite)
        } catch  where KeptLibraryWrites.isUnreachable(error) && accountID != nil {
            if let accountID {
                await KeptLibraryWrites.shared.keep(.artist, itemId: id, isOn: favorite, accountId: accountID)
            }
            guard generation == request else { return }
            await showFavorite(favorite)
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            actionError = String(localized: "Couldn't update this artist's favorite status. Try again.")
        }
    }

    /// The star as asked, in the page and in its saved copies, so the page opened offline shows it too.
    private func showFavorite(_ favorite: Bool) async {
        detail?.isFavorite = favorite
        guard let updated = detail else { return }
        await ScreenResponseCache.save(updated, accountID: cacheAccountID, key: pageKey)
        await SavedPages.save(updated, accountID: cacheAccountID, key: pageKey)
    }
}
