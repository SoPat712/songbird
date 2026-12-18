import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

struct SongMenuPreview: View {
    let song: LibraryTrack
    var facts: ItemFacts? = nil
    var playback: PlaybackFacts? = nil
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    private var currentFacts: ItemFacts? { facts ?? factsStore?.facts(for: song.id) }
    private var currentPlayback: PlaybackFacts? { playback ?? factsStore?.playback(for: song.id) }
    private var isExplicit: Bool { currentFacts?.explicit ?? song.isExplicit ?? false }
    private var metadata: String {
        var shown = song
        shown.playCount = factsStore?.playCount(for: song.id, fallback: song.playCount) ?? song.playCount
        return SongFormatting.previewMetadata(shown, facts: currentFacts, playback: currentPlayback)
    }

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))

        layout {
            ArtworkImage(url: song.track.artworkURL, cornerRadius: 8)
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(MediaTitleFormatting.song(song.track.title))
                        .font(.system(size: titleSize, weight: .bold))
                    if isExplicit {
                        ExplicitBadge()
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                }
                let subtitle = SongFormatting.artistAndDuration(song.track)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let provider = factsStore?.source(for: currentFacts, playback: currentPlayback).provider {
                        SongProviderIcon(provider: provider)
                            .accessibilityHidden(true)
                    }
                    Text(metadata)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        // About the menu's width, so iOS centers the card over the row and the menu lines up under it.
        .frame(idealWidth: 300, maxWidth: 300, alignment: .leading)
        .background(Color(.systemBackground), in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [
                MediaTitleFormatting.song(song.track.title),
                isExplicit ? "Explicit" : nil,
                SongFormatting.artistAndDuration(song.track),
                metadata,
            ].compactMap { $0 }.joined(separator: ", ")
        )
        .task(id: song.id) {
            factsStore?.request([song.id])
        }
        .onChange(of: factsStore?.generation) {
            factsStore?.request([song.id])
        }
    }
}
