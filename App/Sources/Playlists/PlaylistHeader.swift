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

    var body: some View {
        DetailLines(spacing: 4) {
            DetailLines(spacing: 4) {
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

/// What can be done with the playlist itself, in small buttons under Play. They stay on one line: set a little smaller
/// where that takes it, and on a narrow phone without the last, which the page's menu has too. Only the accessibility
/// text sizes take more lines.
struct PlaylistActionChips<Chips: View, Last: View>: View {
    @ViewBuilder let chips: Chips
    @ViewBuilder let last: Last
    @Environment(\.detailAlignment) private var alignment
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fit = PlaylistChipFit.whole

    var body: some View {
        // Less than the gaps between them: closer pieces of glass run into each other.
        GlassEffectContainer(spacing: 4) {
            if dynamicTypeSize.isAccessibilitySize {
                DetailFlow(spacing: 10, lineSpacing: 10, isCentered: alignment == .center) {
                    chips
                    last
                }
                .labelStyle(PlaylistChipLabelStyle(size: 14))
            } else {
                line(fit).fixedSize()
            }
        }
        // As wide as the page lets it be, whatever is in it: that is the room `fitting` goes by.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: alignment.frameAlignment)
        .background { if !dynamicTypeSize.isAccessibilitySize { fitting } }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .tint(nil)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: fit)
        .geometryGroup()
    }

    /// Finds the line that fits, and shows nothing. Shown itself, it built every chip anew when the sidebar made room for
    /// one more: they were gone for a moment, and Sort sometimes stayed dimmed.
    private var fitting: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(PlaylistChipFit.allCases, id: \.self) { fit in
                line(fit).onAppear { self.fit = fit }
            }
        }
        .hidden()
    }

    private func line(_ fit: PlaylistChipFit) -> some View {
        HStack(spacing: fit.isSmall ? 5 : 6) {
            chips
            if fit.showsLast { last }
        }
        .labelStyle(PlaylistChipLabelStyle(size: fit.isSmall ? 13 : 14))
    }
}

/// How much of the chips' line there is room for, in the order they are tried.
private enum PlaylistChipFit: CaseIterable {
    case whole, wholeSmall, withoutLast, withoutLastSmall

    var isSmall: Bool { self == .wholeSmall || self == .withoutLastSmall }
    var showsLast: Bool { self == .whole || self == .wholeSmall }
}

private struct PlaylistChipLabelStyle: LabelStyle {
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        PlaylistChipLabel(title: configuration.title, icon: configuration.icon, size: size)
    }
}

private struct PlaylistChipLabel<Title: View, Icon: View>: View {
    let title: Title
    let icon: Icon
    @ScaledMetric private var size: CGFloat

    init(title: Title, icon: Icon, size: CGFloat) {
        self.title = title
        self.icon = icon
        _size = ScaledMetric(wrappedValue: size, relativeTo: .subheadline)
    }

    var body: some View {
        HStack(spacing: size * 0.22) {
            icon.imageScale(.small)
            title.fixedSize()
        }
        .font(.system(size: size, weight: .semibold))
    }
}

/// Edit, and Done while the playlist is being edited. As wide as the longer word, so the row stays as it is between them.
struct PlaylistEditChip: View {
    let isEditing: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Label {
                ZStack {
                    Text("Edit").opacity(isEditing ? 0 : 1)
                    Text("Done").opacity(isEditing ? 1 : 0)
                }
            } icon: {
                Image(systemName: isEditing ? "checkmark" : "pencil")
            }
        }
        .accessibilityLabel(
            isEditing ? String(localized: "Done editing playlist") : String(localized: "Edit playlist"))
    }
}
