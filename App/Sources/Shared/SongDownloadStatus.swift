import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct SongDownloadStatus: ViewModifier {
    let title: String
    let isDownloaded: Bool
    let isUnavailable: Bool
    @State private var showsExplanation = false

    func body(content: Content) -> some View {
        content
            .disabled(isUnavailable)
            .opacity(isUnavailable ? OfflineDim.rowOpacity : 1)
            .overlay {
                if isUnavailable {
                    Button {
                        showsExplanation = true
                    } label: {
                        Color.clear.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(MediaTitleFormatting.song(title)), isn't downloaded")
                    .accessibilityHint("Connect to your server to play this song")
                }
            }
            .accessibilityValue(isDownloaded ? String(localized: "Downloaded") : "")
            .rarely(showsExplanation) {
                $0.alert("Song isn't downloaded", isPresented: $showsExplanation) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Connect to your server to play this song, or download it before going offline.")
                }
            }
    }
}

/// Downloads an album or removes what the current account keeps of it.
struct AlbumDownloadMenuItems: View {
    let album: AlbumSummary
    let detail: AlbumDetail?
    var accessibilityOnly = false
    @Environment(AccountManager.self) private var accounts
    @State private var downloads = DownloadManager.shared

    /// The album's downloads, whole or in part.
    private var collection: DownloadCollection? {
        guard downloads.accountId == accounts.currentAccountId else { return nil }
        return downloads.collections.first(where: { $0.kind == .album && $0.itemId == album.id })
    }

    private var isKept: Bool {
        guard let collection else { return false }
        // In a list only the album's count can say that some of its songs aren't on the phone, as after downloading one.
        guard let detail else { return album.songCount.map { collection.itemIds.count >= $0 } ?? true }
        let ids = Set(collection.tracks.map(\.id))
        return !detail.tracks.isEmpty && detail.tracks.allSatisfy { ids.contains($0.id) }
    }

    /// From a list the album's songs have to be asked for, which can't happen offline: the tap did nothing.
    private var canDownload: Bool {
        accounts.currentAccountId != nil && (detail != nil || !OfflinePages.isOffline(accounts: accounts))
    }

    var body: some View {
        CollectionDownloadMenuItems(
            // Remove Download shows also while a song is missing, such as one whose own download was removed: the rest
            // could only be removed in Settings.
            isKept: isKept, hasDownload: collection != nil, canDownload: canDownload,
            tracks: detail?.tracks.map(\.track), accessibilityOnly: accessibilityOnly
        ) { quality in
            act {
                if let detail {
                    await downloads.download(album: detail, quality: quality)
                } else {
                    await downloads.download(album: album, quality: quality)
                }
            }
        } remove: {
            act { await downloads.remove(albumId: album.id) }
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
}
