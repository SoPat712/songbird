import DesignSystem
import SongbirdModels
import SwiftUI
import WidgetKit

struct RecentlyPlayedWidgetView: View {
    let snapshot: WidgetSnapshot

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var titleSize = 10.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WidgetHeader(title: "Recently played")
            if snapshot.recentlyPlayed.isEmpty {
                WidgetEmptyState(
                    symbol: "clock.arrow.circlepath", message: "Albums and playlists appear here after you listen.",
                    accessibleMessage: "Listen in Songbird.")
            } else if dynamicTypeSize.isAccessibilitySize, let item = snapshot.recentlyPlayed.first {
                Link(destination: WidgetSharedData.collectionURL(for: item, accountID: snapshot.accountID)) {
                    HStack(spacing: 10) {
                        WidgetArtwork(file: item.artworkFile, itemID: item.id)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text(item.mediaDisplayTitle)
                            .font(.system(size: titleSize, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("\(item.mediaDisplayTitle), \(item.mediaDisplaySubtitle)")
                .accessibilityHint(
                    item.kind == .album
                        ? String(localized: "Opens album in Songbird")
                        : String(localized: "Opens playlist in Songbird"))
            } else {
                HStack(alignment: .top, spacing: 10) {
                    let shown = Array(snapshot.recentlyPlayed.prefix(4))
                    ForEach(shown) { item in
                        Link(destination: WidgetSharedData.collectionURL(for: item, accountID: snapshot.accountID)) {
                            VStack(alignment: .leading, spacing: 4) {
                                WidgetArtwork(file: item.artworkFile, itemID: item.id)
                                    .aspectRatio(1, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .layoutPriority(-1)
                                Text(item.mediaDisplayTitle)
                                    .font(.system(size: titleSize, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("\(item.mediaDisplayTitle), \(item.mediaDisplaySubtitle)")
                        .accessibilityHint(
                            item.kind == .album
                                ? String(localized: "Opens album in Songbird")
                                : String(localized: "Opens playlist in Songbird"))
                    }
                    // Fewer than four keep the size and place they have in a full row.
                    ForEach(shown.count..<4, id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1).accessibilityHidden(true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .widgetURL(WidgetSharedData.nowPlayingURL)
    }
}

extension WidgetSnapshot.Item {
    fileprivate var mediaDisplayTitle: String {
        kind == .album ? MediaTitleFormatting.album(title) : title
    }

    fileprivate var mediaDisplaySubtitle: String {
        kind == .album ? MediaTitleFormatting.artist(subtitle) : subtitle
    }
}

struct PinnedPlaylistsWidgetView: View {
    let snapshot: WidgetSnapshot

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Not "Pinned": a server that keeps no pins shows its first playlists here.
            WidgetHeader(title: "Playlists")
            if let hero = snapshot.pinnedPlaylists.first {
                Link(destination: WidgetSharedData.collectionURL(for: hero, accountID: snapshot.accountID)) {
                    PlaylistHero(item: hero)
                        .frame(
                            height: dynamicTypeSize >= .accessibility3
                                ? 160 : dynamicTypeSize.isAccessibilitySize ? 180 : 200)
                }
                .accessibilityLabel("\(hero.title), \(hero.subtitle)")
                .accessibilityHint("Opens playlist in Songbird")

                ForEach(
                    Array(
                        snapshot.pinnedPlaylists.dropFirst().prefix(
                            dynamicTypeSize >= .accessibility3 ? 0 : dynamicTypeSize.isAccessibilitySize ? 1 : 2))
                ) { item in
                    Link(destination: WidgetSharedData.collectionURL(for: item, accountID: snapshot.accountID)) {
                        PlaylistWidgetRow(item: item)
                    }
                    .accessibilityLabel("\(item.title), \(item.subtitle)")
                    .accessibilityHint("Opens playlist in Songbird")
                }
            } else {
                WidgetEmptyState(
                    symbol: "pin", message: "Playlists you pin in Songbird appear here.",
                    accessibleMessage: "Playlists you pin appear here.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .widgetURL(WidgetSharedData.nowPlayingURL)
    }
}

private struct WidgetHeader: View {
    let title: LocalizedStringKey

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack {
            Text(title)
                .font(.footnote.bold())
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if !dynamicTypeSize.isAccessibilitySize {
                Text("Songbird")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SongbirdColor.accent)
                    .widgetAccentable()
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct PlaylistHero: View {
    let item: WidgetSnapshot.Item

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var mosaicFiles: [String] {
        let files = Array(item.artworkFiles.prefix(4))
        return files.isEmpty ? Array(repeating: item.artworkFile ?? "", count: 4) : files
    }

    private var previewIDs: [String] {
        item.id == "widget-preview-rotation"
            ? ["widget-preview-ember", "widget-preview-northern", "widget-preview-waves", "widget-preview-paper"]
            : Array(repeating: item.id, count: 4)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                ForEach(0..<4) { index in
                    WidgetArtwork(
                        file: mosaicFiles[index % mosaicFiles.count],
                        itemID: previewIDs[index], symbol: "music.note.list"
                    )
                    .frame(maxWidth: .infinity)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.heavy))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                if dynamicTypeSize < .accessibility3 {
                    Text(item.subtitle)
                        .font(.caption2)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
            }
            .foregroundStyle(renderingMode == .fullColor ? .white : .primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassEffect(.regular.tint(.black.opacity(0.25)), in: RoundedRectangle(cornerRadius: 12))
            .padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

private struct PlaylistWidgetRow: View {
    let item: WidgetSnapshot.Item

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 10) {
            WidgetArtwork(file: item.artworkFile, itemID: item.id, symbol: "music.note.list")
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.footnote.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                Text(item.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

private struct WidgetEmptyState: View {
    let symbol: String
    let message: LocalizedStringKey
    let accessibleMessage: LocalizedStringKey

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 8) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(SongbirdColor.accent)
                    .widgetAccentable()
                    .accessibilityHidden(true)
            }
            Text(dynamicTypeSize.isAccessibilitySize ? accessibleMessage : message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Songbird")
    }
}
