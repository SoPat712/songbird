import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

// The parts every song row shares: star gutter · cover with its download badge · title with E /
// subtitle with the duration · source icon · •••.

/// The "…" a song row opens its actions from.
struct SongRowMoreLabel: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.body.weight(.semibold))
            // Its 44-point frame stays put, so past the largest standard size the glyph stops growing: at accessibility
            // sizes it filled the frame and ran into the source mark beside it.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.secondaryText)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }
}

/// The room a row keeps for the "…" its `songContextMenu(moreInset:)` puts there.
struct SongRowMoreSpace: View {
    var body: some View {
        Color.clear
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
    }
}

/// The ••• that ends every song row: the song's menu, the same one a long press opens.
struct SongRowMoreButton: View {
    let song: LibraryTrack
    /// For rows whose song doesn't know whether it's a favorite (On this iPhone), the menu asks the server.
    var loadsFavorite = false

    var body: some View {
        SongRowMoreLabel()
            .songMenu(song, loadsFavorite: loadsFavorite)
            .accessibilityLabel("More")
            .accessibilityHint("Song actions")
    }
}

extension View {
    /// A downloaded song's mark, on the corner of its cover instead of among the row's icons.
    func songCoverDownloadBadge(itemId: String) -> some View {
        modifier(SongCoverDownloadBadge(itemId: itemId))
    }
}

private struct SongCoverDownloadBadge: ViewModifier {
    let itemId: String
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var downloads = DownloadManager.shared

    private var isDownloaded: Bool {
        guard let accountId = accounts?.currentAccountId else { return false }
        return downloads.accountId == accountId && downloads.isDownloaded(itemId)
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomTrailing) {
            if isDownloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.55))
                    .padding(2)
                    .accessibilityLabel("Downloaded")
            }
        }
    }
}
