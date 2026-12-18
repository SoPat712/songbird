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
            .alert("Song isn't downloaded", isPresented: $showsExplanation) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Connect to your server to play this song, or download it before going offline.")
            }
    }
}

struct AlbumDownloadMenuItems: View {
    let album: AlbumSummary
    let detail: AlbumDetail?
    @Environment(AccountManager.self) private var accounts
    @State private var downloads = DownloadManager.shared

    private var isKept: Bool {
        guard downloads.accountId == accounts.currentAccountId,
            let collection = downloads.collections.first(where: { $0.kind == .album && $0.itemId == album.id })
        else { return false }
        guard let detail else { return true }
        let ids = Set(collection.tracks.map(\.id))
        return !detail.tracks.isEmpty && detail.tracks.allSatisfy { ids.contains($0.id) }
    }

    var body: some View {
        Button(
            isKept ? String(localized: "Remove Download") : String(localized: "Download Album"),
            systemImage: isKept ? "trash" : "arrow.down.circle"
        ) {
            let remove = isKept
            let accountId = accounts.currentAccountId
            let connection = accounts.currentMusicConnection
            Task {
                await downloads.activate(accountId: accountId, musicConnection: connection)
                guard accounts.currentAccountId == accountId else { return }
                if remove {
                    await downloads.remove(albumId: album.id)
                } else if let detail {
                    await downloads.download(album: detail)
                } else {
                    await downloads.download(album: album)
                }
            }
        }
        // From a list the album's songs have to be asked for, which can't happen offline: the tap did nothing.
        .disabled(
            accounts.currentAccountId == nil || (!isKept && detail == nil && OfflinePages.isOffline(accounts: accounts))
        )
        .accessibilityLabel(isKept ? String(localized: "Remove Download") : String(localized: "Download Album"))
        if !isKept, detail != nil || !OfflinePages.isOffline(accounts: accounts) {
            DownloadQualityMenu(tracks: detail?.tracks.map(\.track)) { quality in
                let accountId = accounts.currentAccountId
                let connection = accounts.currentMusicConnection
                Task {
                    await downloads.activate(accountId: accountId, musicConnection: connection)
                    guard accounts.currentAccountId == accountId else { return }
                    if let detail {
                        await downloads.download(album: detail, quality: quality)
                    } else {
                        await downloads.download(album: album, quality: quality)
                    }
                }
            }
        }
    }
}
