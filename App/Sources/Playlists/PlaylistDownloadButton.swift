import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The round Download beside Play on a playlist's or a mix's page. It shows how much of the songs is on this device and
/// opens what the "…" menu has for them: the qualities to download at, or Remove Download.
struct PlaylistDownloadButton: View {
    let playlist: PlaylistSummary
    let detail: PlaylistDetail?
    @Environment(AccountManager.self) private var accounts
    @State private var downloads = DownloadManager.shared

    var body: some View {
        let download = PlaylistDownload(playlist: playlist, detail: detail, accounts: accounts, downloads: downloads)
        let phase = download.phase
        Menu {
            PlaylistDownloadMenuItems(playlist: playlist, detail: detail, isWholeMenu: true)
        } label: {
            DetailButtonLabel(text: String(localized: "Download")) { DownloadGlyph(phase: phase) }
        }
        .menuStyle(.button)
        .detailButton()
        .disabled(!download.canDownload && download.collection == nil)
        .accessibilityLabel("Download")
        .accessibilityValue(phase.spoken)
    }
}

/// A playlist's place among the downloads.
@MainActor
struct PlaylistDownload {
    let playlist: PlaylistSummary
    let detail: PlaylistDetail?
    let accounts: AccountManager
    let downloads: DownloadManager

    /// The playlist's downloads, whole or in part.
    var collection: DownloadCollection? {
        guard downloads.accountId == accounts.currentAccountId else { return nil }
        return downloads.collections.first(where: { $0.kind == .playlist && $0.itemId == playlist.id })
    }

    /// Every song is on the phone or on its way.
    var isKept: Bool {
        guard let collection else { return false }
        guard let detail else { return collection.holdsPlaylist(songCount: playlist.songCount) }
        let ids = Set(collection.tracks.map(\.id))
        return !detail.entries.isEmpty && detail.entries.allSatisfy { ids.contains($0.song.id) }
    }

    /// A download asks the server for the whole playlist, which can't happen offline: the tap did nothing.
    var canDownload: Bool { accounts.currentAccountId != nil && !OfflinePages.isOffline(accounts: accounts) }

    var phase: DownloadGlyph.Phase {
        guard let ids = collection?.itemIds, !ids.isEmpty else { return .none }
        let done = ids.count { downloads.isDownloaded($0) }
        if done == ids.count { return isKept ? .done : .none }
        // One whose own download was removed or failed isn't coming: a ring would wait for it for good.
        let isRunning = ids.contains { id in
            switch downloads.state(for: id) {
            case .queued, .downloading: true
            default: false
            }
        }
        return isRunning ? .running(Double(done) / Double(ids.count)) : .none
    }
}

/// How far a download is: the arrow alone, a ring that fills around it, or the mark every song on this device has.
struct DownloadGlyph: View {
    enum Phase: Equatable {
        case none, done
        case running(Double)

        var spoken: String {
            switch self {
            case .none: ""
            case .done: String(localized: "Downloaded")
            case .running(let share): share.formatted(.percent.precision(.fractionLength(0)))
            }
        }
    }

    let phase: Phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var sizeBesideWord: CGFloat = 20

    var body: some View {
        // At the accessibility sizes the button has its word, and the symbol grows with it.
        let size = dynamicTypeSize.isAccessibilitySize ? sizeBesideWord : 20
        Group {
            if case .running(let share) = phase {
                Image(systemName: "arrow.down")
                    .font(.system(size: size / 2, weight: .bold))
                    .frame(width: size, height: size)
                    .background {
                        Circle().stroke(.primary.opacity(0.25), lineWidth: 2)
                        Circle()
                            .trim(from: 0, to: max(0.03, share))
                            .stroke(SongbirdColor.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
            } else {
                Image(systemName: phase == .done ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.system(size: size, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: phase)
        .accessibilityHidden(true)
    }
}
