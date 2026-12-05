import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// "Download at…": one download at a quality of its own, apart from the account's setting.
/// It lists the qualities this account's
/// server makes, each with about what the songs would take on the phone.
struct DownloadQualityMenu: View {
    /// The songs the download would bring, where the page knows them. Without them the list shows no sizes.
    let tracks: [PlayableTrack]?
    let download: @MainActor (DownloadQuality) -> Void
    @Environment(AccountManager.self) private var accounts

    var body: some View {
        let capabilities = accounts.currentCapabilities
        Menu {
            ForEach(DownloadQuality.offered(for: capabilities), id: \.self) { quality in
                Button {
                    download(quality)
                } label: {
                    Text(quality.title(for: capabilities))
                    if let size = Self.size(of: tracks, at: quality, capabilities: capabilities) {
                        Text(size)
                    }
                }
            }
        } label: {
            Label("Download at…", systemImage: "arrow.down.circle.dotted")
        }
        .disabled(accounts.currentAccountId == nil)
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
