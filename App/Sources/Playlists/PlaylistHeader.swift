import DesignSystem
import SongbirdModels
import SwiftUI

/// The top of a playlist's, a mix's and a genre's page: what `DetailHeader` has for a cover made of one picture or four.
struct PlaylistHeader<Lines: View, Actions: View>: View {
    /// What VoiceOver calls it before its name: "PLAYLIST".
    let kind: String
    let title: String
    let facts: String
    var isLoadingFacts = false
    /// Nil while they aren't known.
    let coverURLs: [URL]?
    /// What stands under the facts, such as how the songs are sorted.
    @ViewBuilder let lines: Lines
    @ViewBuilder let actions: Actions

    var body: some View {
        DetailHeader(covers: coverURLs) {
            PlaylistMosaic(urls: coverURLs ?? [])
        } details: {
            DetailWords(kind: kind, title: title, facts: facts, isLoadingFacts: isLoadingFacts) { lines }
        } actions: {
            actions
        }
    }
}

extension PlaylistHeader where Lines == EmptyView {
    init(
        kind: String, title: String, facts: String, isLoadingFacts: Bool = false, coverURLs: [URL]?,
        @ViewBuilder actions: () -> Actions
    ) {
        self.init(
            kind: kind, title: title, facts: facts, isLoadingFacts: isLoadingFacts, coverURLs: coverURLs,
            lines: { EmptyView() }, actions: actions)
    }
}

/// A name and its facts, which VoiceOver reads as one heading.
private struct DetailWords<Lines: View>: View {
    let kind: String
    let title: String
    let facts: String
    let isLoadingFacts: Bool
    @ViewBuilder let lines: Lines
    @Environment(\.detailAlignment) private var alignment

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            VStack(alignment: alignment, spacing: 4) {
                DetailTitle(title: title)
                DetailFacts(facts: facts, isLoading: isLoadingFacts)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([kind, title, facts].filter { !$0.isEmpty }.joined(separator: ", "))
            .accessibilityAddTraits(.isHeader)
            lines
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// How a playlist is sorted, where that isn't its own order.
struct PlaylistSortLine: View {
    let text: String
    let isPreparing: Bool
    @Environment(\.detailAlignment) private var alignment

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(Color.primary.dimmed(0.75))
                .multilineTextAlignment(alignment.textAlignment)
            if isPreparing {
                LoadingDots(size: .small)
                    .controlSize(.mini)
                    .accessibilityLabel("Loading playlist order")
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
        .transition(.opacity)
    }
}

/// What can be done with the playlist itself, in small buttons under Play. They stand side by side, scroll where they
/// don't fit, and wrap at the accessibility text sizes.
struct PlaylistActionChips<Chips: View>: View {
    @ViewBuilder let chips: Chips
    @Environment(\.detailAlignment) private var alignment
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: alignment, spacing: 10) { chips }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { chips }
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) { chips }
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                }
            }
        }
        .labelStyle(PlaylistChipLabelStyle())
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .tint(nil)
        .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
    }
}

private struct PlaylistChipLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title.fixedSize()
        }
        .font(.subheadline.weight(.semibold))
    }
}
