import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Downloads a playlist or removes its retained collection for the current account.
struct PlaylistDownloadMenuItems: View {
    let playlist: PlaylistSummary
    let detail: PlaylistDetail?
    @Environment(AccountManager.self) private var accounts
    @State private var downloads = DownloadManager.shared

    /// The playlist's downloads, whole or in part.
    private var collection: DownloadCollection? {
        guard downloads.accountId == accounts.currentAccountId else { return nil }
        return downloads.collections.first(where: { $0.kind == .playlist && $0.itemId == playlist.id })
    }

    private var isKept: Bool {
        guard let collection else { return false }
        guard let detail else { return collection.holdsPlaylist(songCount: playlist.songCount) }
        let ids = Set(collection.tracks.map(\.id))
        return !detail.entries.isEmpty && detail.entries.allSatisfy { ids.contains($0.song.id) }
    }

    var body: some View {
        if !isKept {
            Button("Download Playlist", systemImage: "arrow.down.circle") {
                act { await downloads.download(playlist: playlist) }
            }
            // A download asks the server for the whole playlist, which can't happen offline: the tap did nothing.
            .disabled(accounts.currentAccountId == nil || OfflinePages.isOffline(accounts: accounts))
        }
        if !isKept, !OfflinePages.isOffline(accounts: accounts) {
            DownloadQualityMenu(tracks: wholeTrackList) { quality in
                act { await downloads.download(playlist: playlist, quality: quality) }
            }
        }
        // Also while a song is missing, such as one whose own download was removed: the rest could only be removed in
        // Settings.
        if collection != nil {
            Button("Remove Download", systemImage: "trash") {
                act { await downloads.remove(playlistId: playlist.id) }
            }
        }
    }

    private func act(_ change: @escaping @MainActor () async -> Void) {
        let accountId = accounts.currentAccountId
        let connection = accounts.currentMusicConnection
        Task {
            await downloads.activate(accountId: accountId, musicConnection: connection)
            guard accounts.currentAccountId == accountId else { return }
            await change()
        }
    }

    /// The playlist's songs when the page holds all of them; a page that has loaded only the first of a long
    /// playlist can't say what the whole would take.
    private var wholeTrackList: [PlayableTrack]? {
        guard let detail, detail.entries.count >= playlist.songCount else { return nil }
        return detail.entries.map(\.song.track)
    }
}
