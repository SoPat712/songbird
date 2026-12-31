import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Downloads a playlist or removes its retained collection for the current account.
struct PlaylistDownloadMenuItems: View {
    let playlist: PlaylistSummary
    let detail: PlaylistDetail?
    var accessibilityOnly = false
    /// The whole menu of a button that says Download itself: the qualities stand in it, not one level down.
    var isWholeMenu = false
    @Environment(AccountManager.self) private var accounts
    @State private var downloads = DownloadManager.shared

    var body: some View {
        let download = PlaylistDownload(playlist: playlist, detail: detail, accounts: accounts, downloads: downloads)
        CollectionDownloadMenuItems(
            // Remove Download shows also while a song is missing, such as one whose own download was removed: the rest
            // could only be removed in Settings.
            isKept: download.isKept, hasDownload: download.collection != nil, canDownload: download.canDownload,
            tracks: wholeTrackList, accessibilityOnly: accessibilityOnly, isWholeMenu: isWholeMenu
        ) { quality in
            act { await downloads.download(playlist: playlist, quality: quality) }
        } remove: {
            act { await downloads.remove(playlistId: playlist.id) }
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
