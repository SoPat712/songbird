import DesignSystem
import SongbirdModels
import SwiftUI

struct HomeStoredMixCard: View {
    let mix: HomeStoredMix
    let width: CGFloat
    /// Lower than it is wide in a tablet's row of few mixes; otherwise the card is a square.
    var height: CGFloat?
    var isGridTile = false
    var isLoading = false
    let open: @MainActor () -> Void
    /// Loads the mix and starts it, without opening it.
    var play: (@MainActor () -> Void)? = nil
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @State private var palette: ArtworkPalette?

    /// A phone's card, with a lower panel.
    private var isCompact: Bool { !usesTabletLayout && width < HomeMixCardText.narrowCard }
    private var metadata: String {
        "\(HomeFormatting.songCount(mix.summary.itemCount, locale: locale)) · \(HomeFormatting.duration(mix.summary.duration, locale: locale))"
    }
    private var reason: String? {
        HomeFormatting.mixReason(mix.summary.description, title: mix.summary.name)
    }
    private var subtitle: String {
        switch mix.summary.state {
        case .ready: isLoading ? String(localized: "Loading…") : metadata
        case .building: String(localized: "Building…")
        case .needsListening: String(localized: "Keep listening to build this")
        case .empty: String(localized: "No songs in this mix yet")
        }
    }

    var body: some View {
        Button(action: open) {
            if dynamicTypeSize.isAccessibilitySize {
                infoPanel.padding(10)
                    .frame(width: width)
                    .frame(minHeight: height ?? width, alignment: .bottom)
                    .background { MixArtwork(summary: mix.summary, palette: $palette) }
                    .clipShape(.rect(cornerRadius: SongbirdRadius.cardLarge, style: .continuous))
                    .contentShape(.rect(cornerRadius: SongbirdRadius.cardLarge, style: .continuous))
            } else {
                MixArtwork(summary: mix.summary, palette: $palette)
                    .frame(width: width, height: height ?? width)
                    .overlay(alignment: .bottom) {
                        infoPanel.padding(10)
                    }
                    .clipShape(.rect(cornerRadius: SongbirdRadius.cardLarge, style: .continuous))
                    .contentShape(.rect(cornerRadius: SongbirdRadius.cardLarge, style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift, isEnabled: isGridTile)
        .disabled(!mix.isReady || isLoading)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            [mix.summary.name, mix.isReady ? metadata : subtitle, reason]
                .compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityValue(isLoading ? String(localized: "Loading") : "")
        .accessibilityHint(mix.isReady ? String(localized: "Open mix") : "")
        .accessibilityActions {
            if mix.isReady, !isLoading, let play {
                Button("Play \(mix.summary.name)", action: play)
            }
        }
    }

    private var infoPanel: some View {
        HomeMixCardPanel(palette: palette, isCompact: isCompact) {
            HomeMixCardText(
                title: mix.summary.name, subtitle: subtitle, isNarrow: width < HomeMixCardText.narrowCard,
                isCompact: isCompact
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            if mix.isReady {
                if let play {
                    Button(action: play) {
                        HomePlayGlyph(isLoading: isLoading, size: isCompact ? 36 : 44)
                    }
                    .buttonStyle(.plain)
                    .contentShape(.circle)
                    .disabled(isLoading)
                    .accessibilityLabel("Play \(mix.summary.name)")
                } else {
                    HomePlayGlyph(isLoading: isLoading, size: isCompact ? 36 : 44)
                }
            }
        }
    }
}

private struct HomeMixCardPanel<Content: View>: View {
    let palette: ArtworkPalette?
    let isCompact: Bool
    let content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(palette: ArtworkPalette?, isCompact: Bool, @ViewBuilder content: () -> Content) {
        self.palette = palette
        self.isCompact = isCompact
        self.content = content()
    }

    /// A deep shade of the cover the panel lies on. Black, the same under every cover, looked like a piece of another
    /// app in light mode.
    private var tint: Color {
        guard let cover = palette?.background.resolve(in: EnvironmentValues()) else { return .black.opacity(0.38) }
        let shade = CoverWash.panel(red: Double(cover.red), green: Double(cover.green), blue: Double(cover.blue))
        return Color(red: shade.red, green: shade.green, blue: shade.blue).opacity(0.62)
    }

    var body: some View {
        HStack(spacing: 10) {
            content
        }
        .padding(.leading, isCompact ? 14 : 16)
        .padding(.trailing, 10)
        // Shows only once the words outgrow the panel's usual height: a name on two lines in large text touched its edges.
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 12 : 9)
        .frame(maxWidth: .infinity, minHeight: isCompact ? 62 : 76)
        // Dark in light mode too: the words are white, and on light glass over a pale cover they were unreadable.
        .glassEffect(.regular.tint(tint), in: .rect(cornerRadius: SongbirdRadius.card))
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: palette)
        .environment(\.colorScheme, .dark)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct HomeMixCardText: View {
    /// A tablet's cards share a row and can be as narrow as a phone's.
    static let narrowCard: CGFloat = 300

    let title: String
    let subtitle: String
    /// Beside the play button a narrow card has room for a dozen letters: the name is a little smaller there and goes
    /// on in a second line, where it was cut off after its first word.
    var isNarrow = false
    var isCompact = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 19
    @ScaledMetric(relativeTo: .title3) private var narrowTitleSize: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 1 : 3) {
            Text(title)
                .font(.system(size: isNarrow ? narrowTitleSize : titleSize, weight: .heavy))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : isNarrow ? 2 : 1)
                .truncationMode(.tail)
            Text(subtitle)
                .font(isCompact ? .caption : .footnote)
                .opacity(0.85)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private enum HomeMixCardPreviewData {
    static func storedMix(_ state: AllstarrMix.State = .ready, name: String = "Heavy Rotation") -> HomeStoredMix {
        HomeStoredMix(
            summary: AllstarrMix(
                id: state.rawValue, kind: "on-repeat", name: name,
                description: "Your most played, last 30 days", state: state,
                itemCount: state == .ready ? 17 : 0, duration: state == .ready ? 3_128 : 0,
                updatedAt: nil, coverURL: nil, inApps: true, playlistId: nil
            ),
            coverURLs: []
        )
    }
}

#Preview("Mix cards") {
    NavigationStack {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                HomeStoredMixCard(mix: HomeMixCardPreviewData.storedMix(), width: 232, open: {}, play: {})
                HomeStoredMixCard(mix: HomeMixCardPreviewData.storedMix(), width: 300, open: {}, play: {})
            }
            .padding(20)
        }
    }
}

#Preview("Mix cards · Grid", traits: .fixedLayout(width: 600, height: 400)) {
    NavigationStack {
        HStack(spacing: 16) {
            HomeStoredMixCard(mix: HomeMixCardPreviewData.storedMix(), width: 266, isGridTile: true, open: {}, play: {})
            HomeStoredMixCard(mix: HomeMixCardPreviewData.storedMix(), width: 266, isGridTile: true, open: {})
        }
        .padding(20)
    }
    .preferredColorScheme(.dark)
}

#Preview("Mix cards · States") {
    ScrollView(.horizontal) {
        HStack(spacing: 14) {
            HomeStoredMixCard(mix: HomeMixCardPreviewData.storedMix(), width: 300, isLoading: true, open: {})
            ForEach([AllstarrMix.State.building, .needsListening, .empty], id: \.self) { state in
                HomeStoredMixCard(mix: HomeMixCardPreviewData.storedMix(state), width: 300, open: {})
            }
        }
        .padding(20)
    }
}

#Preview("Mix cards · Accessibility") {
    NavigationStack {
        ScrollView {
            VStack(spacing: 16) {
                HomeStoredMixCard(
                    mix: HomeMixCardPreviewData.storedMix(name: "Heavy Rotation for Long Evenings by the Lake"),
                    width: 350, open: {}, play: {}
                )
                HomeStoredMixCard(mix: HomeMixCardPreviewData.storedMix(.needsListening), width: 350, open: {})
            }
            .padding(20)
        }
    }
    .dynamicTypeSize(.accessibility5)
    .preferredColorScheme(.dark)
}
