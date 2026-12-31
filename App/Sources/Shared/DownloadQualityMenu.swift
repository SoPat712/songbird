import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// A download's quality: the account's usual one first, then the others this account's server makes, for one download
/// apart from the account's setting. Each says about what the songs would take on the phone.
struct DownloadQualityMenu: View {
    /// The rows alone, inside a menu of their own.
    var isWholeMenu = false
    var title = String(localized: "Download at…")
    var symbol = "arrow.down.circle.dotted"
    /// The songs the download would bring, where the page knows them. Without them the list shows no sizes.
    let tracks: [PlayableTrack]?
    /// Removes what is already on the phone, for an album or a playlist that is only partly there.
    var remove: (@MainActor () -> Void)?
    let download: @MainActor (DownloadQuality) -> Void
    @Environment(AccountManager.self) private var accounts

    var body: some View {
        if isWholeMenu {
            rows
        } else {
            Menu {
                rows
            } label: {
                Label(title, systemImage: symbol)
            }
            .disabled(accounts.currentAccountId == nil)
        }
    }

    @ViewBuilder private var rows: some View {
        let capabilities = accounts.currentCapabilities
        let offered = DownloadQuality.offered(for: capabilities)
        let usual = usualQuality.flatMap { offered.contains($0) ? $0 : nil }
        if let usual {
            Section("Your usual quality") { row(usual, capabilities: capabilities) }
        }
        ForEach(offered.filter { $0 != usual }, id: \.self) { row($0, capabilities: capabilities) }
        if let remove {
            Section { Button("Remove Download", systemImage: "trash", action: remove) }
        }
    }

    /// The account's own setting, once its downloads are loaded.
    private var usualQuality: DownloadQuality? {
        let downloads = DownloadManager.shared
        return downloads.accountId == accounts.currentAccountId ? downloads.settings.quality : nil
    }

    private func row(_ quality: DownloadQuality, capabilities: AllstarrCapabilities?) -> some View {
        Button {
            download(quality)
        } label: {
            Text(quality.title(for: capabilities))
            if let size = Self.size(of: tracks, at: quality, capabilities: capabilities) {
                Text(size)
            }
        }
    }

    /// "About 96 MB": what `tracks` would take at `quality`, or nil when that can't be said.
    static func size(
        of tracks: [PlayableTrack]?, at quality: DownloadQuality, capabilities: AllstarrCapabilities?
    ) -> String? {
        guard let tracks, !tracks.isEmpty else { return nil }
        let estimate = DownloadSizeEstimate.estimate(for: tracks, quality: quality, capabilities: capabilities)
        guard estimate.bytes > 0 else { return nil }
        return String(localized: "About \(estimate.bytes.formatted(.byteCount(style: .file)))")
    }
}

/// Everything about downloading an album or a playlist in one menu row, as in a song's menu: Download opens the
/// qualities, and once every song is here the row is Remove Download. iOS builds each row of a menu before the menu
/// shows, so fewer rows open sooner.
struct CollectionDownloadMenuItems: View {
    /// Every song is on the phone or on its way.
    let isKept: Bool
    /// At least one song is, so there is something to remove.
    let hasDownload: Bool
    let canDownload: Bool
    let tracks: [PlayableTrack]?
    /// For VoiceOver's actions: downloading at the usual quality and removing are each an action of their own.
    var accessibilityOnly = false
    /// These items are all of a menu, whose button says Download.
    var isWholeMenu = false
    /// Downloads at the quality picked, or at the account's when nil.
    let download: @MainActor (DownloadQuality?) -> Void
    let remove: @MainActor () -> Void

    var body: some View {
        if accessibilityOnly {
            if !isKept {
                Button("Download", systemImage: "arrow.down.circle") { download(nil) }
                    .disabled(!canDownload)
                if canDownload { DownloadQualityMenu(tracks: tracks) { download($0) } }
            }
            if hasDownload { removeButton }
        } else if isKept {
            removeButton
        } else if canDownload {
            DownloadQualityMenu(
                isWholeMenu: isWholeMenu, title: String(localized: "Download"), symbol: "arrow.down.circle",
                tracks: tracks,
                remove: hasDownload ? remove : nil
            ) { download($0) }
        } else {
            // There is no quality to pick, so the row is greyed and opens nothing; what is here can still be removed.
            Button("Download", systemImage: "arrow.down.circle") {}
                .disabled(true)
            if hasDownload { removeButton }
        }
    }

    private var removeButton: some View {
        Button("Remove Download", systemImage: "trash", action: remove)
    }
}
