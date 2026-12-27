import DesignSystem
import SongbirdModels
import SwiftUI

struct HomeMixCard: View {
    let mix: Mix
    let width: CGFloat
    /// Lower than it is wide in a tablet's row of few mixes; otherwise the card is a square.
    var height: CGFloat?
    var isGridTile = false
    let play: @MainActor () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @State private var palette: ArtworkPalette?

    private var coverURLs: [URL] {
        // Songs' artwork first; a mix-level cover only when no song has art.
        let songCovers = mix.tracks.compactMap(\.artworkURL)
        return songCovers.isEmpty ? mix.coverURLs : songCovers
    }
    private var reason: String? { HomeFormatting.mixReason(mix.reason, title: mix.title) }

    var body: some View {
        card
            .clipShape(.rect(cornerRadius: SongbirdRadius.cardLarge, style: .continuous))
            .hoverEffect(.lift, isEnabled: isGridTile)
            .task(id: coverURLs) {
                palette = MixArtworkCache.knownPalette(for: coverURLs)
                let loaded = await MixArtworkCache.palette(for: coverURLs)
                guard !Task.isCancelled else { return }
                palette = loaded
            }
    }

    @ViewBuilder
    private var card: some View {
        if dynamicTypeSize.isAccessibilitySize {
            infoPanel.padding(10)
                .frame(width: width)
                .frame(minHeight: height ?? width, alignment: .bottom)
                .background {
                    NavigationLink(value: AnyHashable(mix)) {
                        HomeMixCardArtwork(urls: coverURLs)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
                }
        } else {
            ZStack(alignment: .bottom) {
                NavigationLink(value: AnyHashable(mix)) {
                    HomeMixCardArtwork(urls: coverURLs)
                        .frame(width: width, height: height ?? width)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                infoPanel.padding(10)
            }
            .frame(width: width, height: height ?? width)
        }
    }

    private var infoPanel: some View {
        HomeMixCardPanel(palette: palette) {
            NavigationLink(value: AnyHashable(mix)) {
                HomeMixCardText(
                    title: mix.title, subtitle: HomeFormatting.mixMetadata(mix, locale: locale),
                    isNarrow: usesTabletLayout && width < HomeMixCardText.narrowCard
                )
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(
                [mix.title, HomeFormatting.mixMetadata(mix, locale: locale), reason]
                    .compactMap { $0 }.joined(separator: ", ")
            )
            .accessibilityHint("Open mix")

            Button(action: play) {
                HomeMixPlayIcon()
            }
            .buttonStyle(.plain)
            .contentShape(.circle)
            .disabled(mix.tracks.isEmpty)
            .accessibilityLabel("Play \(mix.title)")
        }
    }
}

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
        HomeMixCardPanel(palette: palette) {
            HomeMixCardText(
                title: mix.summary.name, subtitle: subtitle,
                isNarrow: usesTabletLayout && width < HomeMixCardText.narrowCard
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            if mix.isReady {
                if let play {
                    Button(action: play) {
                        HomeMixPlayIcon(isLoading: isLoading)
                    }
                    .buttonStyle(.plain)
                    .contentShape(.circle)
                    .disabled(isLoading)
                    .accessibilityLabel("Play \(mix.summary.name)")
                } else {
                    HomeMixPlayIcon(isLoading: isLoading)
                }
            }
        }
    }
}

private struct HomeMixCardArtwork: View {
    let urls: [URL]

    private var covers: [URL] {
        var seen: Set<URL> = []
        return Array(urls.filter { seen.insert($0).inserted }.prefix(4))
    }

    var body: some View {
        let covers = self.covers
        GeometryReader { geometry in
            if covers.count < 4 {
                // One cover (often the mix's own drawn cover) fills the card; tiling it reads as a glitch.
                ArtworkImage(url: covers.first, cornerRadius: 0)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            } else {
                VStack(spacing: 0) {
                    ForEach(0..<2) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<2) { column in
                                ArtworkImage(url: covers[row * 2 + column], cornerRadius: 0)
                                    .frame(width: geometry.size.width / 2, height: geometry.size.height / 2)
                            }
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct HomeMixCardPanel<Content: View>: View {
    let palette: ArtworkPalette?
    let content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(palette: ArtworkPalette?, @ViewBuilder content: () -> Content) {
        self.palette = palette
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
        .padding(.leading, 16)
        .padding(.trailing, 10)
        // Shows only once the words outgrow the panel's usual height: a name on two lines in large text touched its edges.
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 12 : 9)
        .frame(maxWidth: .infinity, minHeight: 76)
        // Dark in light mode too: the words are white, and on light glass over a pale cover they were unreadable.
        .glassEffect(.regular.tint(tint), in: .rect(cornerRadius: SongbirdRadius.card))
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: palette)
        .environment(\.colorScheme, .dark)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct HomeMixCardText: View {
    /// A tablet's cards share a row and can be narrower than a phone's one.
    static let narrowCard: CGFloat = 300

    let title: String
    let subtitle: String
    /// Beside the play button a narrow card has room for a dozen letters: the name is a little smaller there and goes
    /// on in a second line, where it was cut off after its first word.
    var isNarrow = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 19
    @ScaledMetric(relativeTo: .title3) private var narrowTitleSize: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: isNarrow ? narrowTitleSize : titleSize, weight: .heavy))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : isNarrow ? 2 : 1)
                .truncationMode(.tail)
            Text(subtitle)
                .font(.footnote)
                .opacity(0.85)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct HomeMixPlayIcon: View {
    var isLoading = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isLoading {
                LoadingDots(size: .small, color: .black)
                    .transition(.opacity)
            } else {
                Image(systemName: "play.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.black)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoading)
        .frame(width: 44, height: 44)
        .background(.white.opacity(0.92), in: .circle)
        .shadow(color: .black.opacity(0.25), radius: 6, y: 4)
        .accessibilityHidden(true)
    }
}

private enum HomeMixCardPreviewData {
    static let mix = Mix(
        id: "heavy-rotation", title: "Heavy Rotation", reason: "Your most played, last 30 days",
        tracks: (0..<17).map { index in
            PlayableTrack(id: "rotation-\(index)", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 184)
        },
        coverURLs: []
    )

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
                HomeMixCard(mix: HomeMixCardPreviewData.mix, width: 300, play: {})
                HomeStoredMixCard(mix: HomeMixCardPreviewData.storedMix(), width: 300, open: {})
            }
            .padding(20)
        }
    }
}

#Preview("Mix cards · Grid", traits: .fixedLayout(width: 600, height: 400)) {
    NavigationStack {
        HStack(spacing: 16) {
            HomeMixCard(mix: HomeMixCardPreviewData.mix, width: 266, isGridTile: true, play: {})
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
                HomeMixCard(
                    mix: Mix(
                        id: "long-title", title: "Heavy Rotation for Long Evenings by the Lake",
                        reason: HomeMixCardPreviewData.mix.reason, tracks: HomeMixCardPreviewData.mix.tracks,
                        coverURLs: []
                    ),
                    width: 350, play: {}
                )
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
