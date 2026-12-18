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

    private var isKept: Bool {
        guard downloads.accountId == accounts.currentAccountId,
            let collection = downloads.collections.first(where: { $0.kind == .playlist && $0.itemId == playlist.id })
        else { return false }
        guard let detail else { return true }
        let ids = Set(collection.tracks.map(\.id))
        return !detail.entries.isEmpty && detail.entries.allSatisfy { ids.contains($0.song.id) }
    }

    var body: some View {
        Button(
            isKept ? String(localized: "Remove Download") : String(localized: "Download Playlist"),
            systemImage: isKept ? "trash" : "arrow.down.circle"
        ) {
            let remove = isKept
            let accountId = accounts.currentAccountId
            let connection = accounts.currentMusicConnection
            Task {
                await downloads.activate(accountId: accountId, musicConnection: connection)
                guard accounts.currentAccountId == accountId else { return }
                if remove {
                    await downloads.remove(playlistId: playlist.id)
                } else {
                    await downloads.download(playlist: playlist)
                }
            }
        }
        // A download asks the server for the whole playlist, which can't happen offline: the tap did nothing.
        .disabled(accounts.currentAccountId == nil || (!isKept && OfflinePages.isOffline(accounts: accounts)))
        .accessibilityLabel(isKept ? String(localized: "Remove Download") : String(localized: "Download Playlist"))
        if !isKept, !OfflinePages.isOffline(accounts: accounts) {
            DownloadQualityMenu(tracks: wholeTrackList) { quality in
                let accountId = accounts.currentAccountId
                let connection = accounts.currentMusicConnection
                Task {
                    await downloads.activate(accountId: accountId, musicConnection: connection)
                    guard accounts.currentAccountId == accountId else { return }
                    await downloads.download(playlist: playlist, quality: quality)
                }
            }
        }
    }

    /// The playlist's songs when the page holds all of them; a page that has loaded only the first of a long
    /// playlist can't say what the whole would take.
    private var wholeTrackList: [PlayableTrack]? {
        guard let detail, detail.entries.count >= playlist.songCount else { return nil }
        return detail.entries.map(\.song.track)
    }
}
