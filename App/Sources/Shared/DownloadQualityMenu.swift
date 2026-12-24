import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// A download's quality: the account's usual one first, then the others this account's server makes, for one download
/// apart from the account's setting. Each says about what the songs would take on the phone.
struct DownloadQualityMenu: View {
    var title = String(localized: "Download at…")
    var symbol = "arrow.down.circle.dotted"
    /// The songs the download would bring, where the page knows them. Without them the list shows no sizes.
    let tracks: [PlayableTrack]?
    let download: @MainActor (DownloadQuality) -> Void
    @Environment(AccountManager.self) private var accounts

    var body: some View {
        let capabilities = accounts.currentCapabilities
        let offered = DownloadQuality.offered(for: capabilities)
        let usual = usualQuality.flatMap { offered.contains($0) ? $0 : nil }
        Menu {
            if let usual {
                Section("Your usual quality") { row(usual, capabilities: capabilities) }
            }
            ForEach(offered.filter { $0 != usual }, id: \.self) { row($0, capabilities: capabilities) }
        } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(accounts.currentAccountId == nil)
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
