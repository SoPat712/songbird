import DesignSystem
import LyricsKit
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// What a downloaded song needs besides its audio to be whole with no server: its cover, its artist's photo and its
/// lyrics.
/// Before this a cover was on the phone only if it had been drawn once, lyrics only if they had been shown once,
/// and both sat in Caches, which iOS empties when the phone runs short of space.
///
/// Each time the downloads change, the covers of downloaded songs are copied to a folder that lasts (fetched first
/// where they aren't here yet), the photos of their artists with them, and the lyrics of songs not yet looked at are
/// asked for, one song at a time, and kept with the saved pages. Songs already looked at are remembered across
/// launches, so a library of downloads is gone through once.
///
/// The lyrics kept should be the ones the player would show online, word by word where a version with word times
/// exists. Allstarr answers the first ask for a song with the best
/// version that has arrived so far, often the file's own line-timed lyrics, while slower sources are still being
/// asked; the word-timed one is in effect a few seconds later. So a song whose first answer has no word times is
/// asked once more after that, and a song the server says has new lyrics (`lyrics.updated`) is read again.
///
/// Without allstarr, and with LRCLIB switched on, a new download whose server has no timed lyrics gets LRCLIB's. The
/// downloads from before that are left alone, or switching it on would go through a whole library: those songs look for
/// theirs when they are played.
@MainActor
final class DownloadExtras {
    static let shared = DownloadExtras()

    private static let checkedKey = "download-extras-checked"
    private static let photosKey = "download-extras-artists"
    /// How long after a song's first ask its second one waits: the server's whole lookup is over within 15 s.
    static var secondLookDelay: Duration = .seconds(15)

    private var task: Task<Void, Never>?
    private weak var accounts: AccountManager?
    private var changedLook: Task<Void, Never>?
    /// The songs whose lyrics have been looked for (kept, or found to have none), for the account they were read for.
    private var checked: (accountID: UUID, songs: Set<String>)?
    /// The photos of the downloaded songs' artists by the artist's id. An artist without one is noted as empty and asked
    /// about again the next time the app runs, since a server can find a photo later.
    private var photos: (accountID: UUID, urls: [String: String])?

    /// What decides whether the downloads are worth another look.
    struct Key: Equatable {
        let accountID: UUID?
        let downloads: UUID
        let isOffline: Bool
        let hasConnection: Bool
    }

    static func key(accounts: AccountManager, downloads: DownloadManager = .shared) -> Key {
        Key(
            accountID: accounts.currentAccountId, downloads: downloads.downloadedItemsRevision,
            isOffline: downloads.isOffline, hasConnection: accounts.currentMusicConnection != nil
        )
    }

    /// Looks at the current account's downloads again; a look under way gives way to the new one.
    func check(accounts: AccountManager, downloads: DownloadManager = .shared) {
        self.accounts = accounts
        if DownloadedLyrics.serverChanged == nil {
            DownloadedLyrics.serverChanged = { [weak self] itemId, accountId in
                self?.lyricsChanged(itemId, accountId: accountId)
            }
        }
        task?.cancel()
        guard let accountID = accounts.currentAccountId, downloads.accountId == accountID else { return }
        let tracks = downloads.downloadedItems.map(\.track)
        let connection = downloads.isOffline ? nil : accounts.currentMusicConnection
        let rich = accounts.currentCapabilities?.supports(.lyricsRich) == true
        task = Task { [weak self] in
            await self?.run(
                accountID: accountID, tracks: tracks, connection: connection, rich: rich, downloads: downloads
            ) { [weak accounts] in accounts?.lrclibSong(for: $0) }
        }
    }

    /// The server has other lyrics for a song now. Where the song is downloaded, its kept copy is read again,
    /// a moment later so a burst of changes (an album being matched) is one look.
    private func lyricsChanged(_ itemId: String, accountId: UUID?, downloads: DownloadManager = .shared) {
        guard let accountId, downloads.accountId == accountId, downloads.isDownloaded(itemId) else { return }
        if checked?.accountID == accountId { checked?.songs.remove(itemId) } else { forgotten.insert(itemId) }
        changedLook?.cancel()
        changedLook = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, let accounts = self.accounts else { return }
            self.check(accounts: accounts)
        }
    }

    /// New downloads LRCLIB couldn't be asked about, tried again at the next look. Not kept across launches: they look for
    /// theirs when they are played.
    private var unanswered: Set<String> = []

    /// Songs to read again whose account's list of looked-at songs wasn't loaded yet when the server said so.
    private var forgotten: Set<String> = []

    /// Waits for the look under way: for a test that cuts the line right after a download.
    func settle() async {
        await task?.value
    }

    private func run(
        accountID: UUID, tracks: [PlayableTrack], connection: MusicAccountConnection?, rich: Bool,
        downloads: DownloadManager, lrclibSong: @MainActor (PlayableTrack) -> LrclibSong?
    ) async {
        // Covers: one address per album, and most are on the phone already, where keeping one is a file copy.
        // Offline that copy still happens; a cover that isn't here waits for the server.
        let covers = Array(Set(tracks.compactMap(\.artworkURL)))
        let kept = await ArtworkPipeline.shared.keep(covers)
        guard !Task.isCancelled else { return }
        await keepPhotos(accountID: accountID, tracks: tracks, library: connection?.musicLibrary)
        guard !Task.isCancelled else { return }
        // Covers of removed downloads go, but only once every cover still wanted is safely kept: a cover whose
        // newer version couldn't be fetched just now must not lose the copy it has.
        let wanted = kept.count == covers.count ? await downloads.wantedExtras() : nil
        guard !Task.isCancelled else { return }
        if let wanted {
            var pictures = Array(wanted.covers)
            for account in wanted.songs.keys { pictures += await savedPhotos(account).values.compactMap(URL.init) }
            guard !Task.isCancelled else { return }
            await ArtworkPipeline.shared.keepOnly(pictures)
        }

        if checked?.accountID != accountID {
            let saved = await SavedPageStore.shared.page([String].self, accountID: accountID, key: Self.checkedKey)
                .value
            guard !Task.isCancelled else { return }
            checked = (accountID, Set(saved ?? []).subtracting(forgotten))
            forgotten.removeAll()
        }
        // The lyrics of removed downloads go too, and are looked for again should the song come back.
        let removed = wanted.map { (checked?.songs ?? []).subtracting($0.songs[accountID] ?? []) } ?? []
        if !removed.isEmpty {
            for id in removed { await DownloadedLyrics.forget(itemId: id, accountId: accountID) }
            guard !Task.isCancelled, checked?.accountID == accountID else { return }
            checked?.songs.subtract(removed)
            await saveChecked(accountID)
        }
        guard let connection, !tracks.isEmpty, !Task.isCancelled else { return }
        let library = connection.musicLibrary
        var sinceSaved = 0
        var failures = 0
        // Songs whose first answer had no word times, with when they were asked.
        var again: [(track: PlayableTrack, asked: ContinuousClock.Instant)] = []
        func looked(at track: PlayableTrack) async -> Bool {
            guard checked?.accountID == accountID else { return false }
            checked?.songs.insert(track.id)
            sinceSaved += 1
            if sinceSaved >= 25 {
                sinceSaved = 0
                await saveChecked(accountID)
            }
            return true
        }
        for track in tracks where checked?.songs.contains(track.id) != true {
            guard !Task.isCancelled else { break }
            do {
                let lyrics = try await library.lyrics(itemId: track.id, allstarrRich: rich)
                if let lyrics { await DownloadedLyrics.keep(lyrics, itemId: track.id, accountId: accountID) }
                if let song = lrclibSong(track), await !LrclibLyrics.shared.completeDownload(of: song) {
                    unanswered.insert(track.id)
                }
                failures = 0
                // Only a server that has word-timed versions to give is asked twice.
                if rich, lyrics?.timing != .word {
                    again.append((track, .now))
                    continue
                }
            } catch {
                // A song whose lyrics couldn't be read is asked about again at the next look, and after three in a
                // row the server is left alone until then: it has stopped answering, or is busy.
                failures += 1
                if error is CancellationError || failures >= 3 { break }
                continue
            }
            guard await looked(at: track) else { return }
        }
        // The second ask. A song it couldn't be made for is looked at from the start next time.
        for (track, asked) in again where failures < 3 {
            guard !Task.isCancelled else { break }
            let wait = Self.secondLookDelay - asked.duration(to: .now)
            if wait > .zero {
                do { try await Task.sleep(for: wait) } catch { break }
            }
            do {
                if let lyrics = try await library.lyrics(itemId: track.id, allstarrRich: rich), lyrics.timing == .word {
                    await DownloadedLyrics.keep(lyrics, itemId: track.id, accountId: accountID)
                }
                failures = 0
            } catch {
                failures += 1
                if error is CancellationError { break }
                continue
            }
            guard await looked(at: track) else { return }
        }
        if sinceSaved > 0 { await saveChecked(accountID) }
        for track in tracks {
            guard !Task.isCancelled, unanswered.contains(track.id), let song = lrclibSong(track) else { continue }
            guard await LrclibLyrics.shared.completeDownload(of: song) else { break }
            unanswered.remove(track.id)
        }
    }

    /// Keeps the photos of the songs' artists: offline their pages and rows had only the stand-in, unless the photo
    /// happened to be in the cache still. An artist is forgotten with the last of their songs.
    private func keepPhotos(accountID: UUID, tracks: [PlayableTrack], library: (any MusicLibraryClient)?) async {
        if photos?.accountID != accountID {
            let saved = await savedPhotos(accountID)
            guard !Task.isCancelled else { return }
            photos = (accountID, saved)
        }
        let artists = Set(tracks.compactMap(\.artistId).filter { !$0.isEmpty })
        let known = photos?.urls ?? [:]
        OnPhoneLibrary.shared.show(photos: known, accountID: accountID)
        guard !artists.isEmpty else { return }
        var urls = known.filter { artists.contains($0.key) }
        if let library {
            var failures = 0
            for id in artists.subtracting(urls.keys).sorted() {
                do {
                    urls[id] = try await library.artistSummary(id: id).artworkURL?.absoluteString ?? ""
                    failures = 0
                } catch {
                    // An artist the server no longer has is skipped. One that doesn't answer, or refuses everything, is
                    // left alone until the next look.
                    failures += 1
                    if KeptLibraryWrites.isUnreachable(error) || failures >= 10 { break }
                }
                // The first look can be a long one: what is known by then stays known.
                guard !Task.isCancelled else { break }
            }
        }
        guard photos?.accountID == accountID else { return }
        if urls != known {
            photos = (accountID, urls)
            OnPhoneLibrary.shared.show(photos: urls, accountID: accountID)
            try? await SavedPageStore.shared.save(
                urls.filter { !$0.value.isEmpty }, accountID: accountID, key: Self.photosKey)
        }
        guard !Task.isCancelled else { return }
        _ = await ArtworkPipeline.shared.keep(urls.values.compactMap(URL.init))
    }

    private func savedPhotos(_ accountID: UUID) async -> [String: String] {
        if let photos, photos.accountID == accountID { return photos.urls }
        return await SavedPageStore.shared.page([String: String].self, accountID: accountID, key: Self.photosKey)
            .value ?? [:]
    }

    private func saveChecked(_ accountID: UUID) async {
        guard let checked, checked.accountID == accountID else { return }
        try? await SavedPageStore.shared.save(checked.songs.sorted(), accountID: accountID, key: Self.checkedKey)
    }
}
