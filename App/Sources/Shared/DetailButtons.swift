import DesignSystem
import SwiftUI

/// The one row of buttons on every page about one thing: a round Shuffle, a wide Play in the accent, then what the page
/// has of its own, round too: an album's star, a playlist's download. At the accessibility text sizes they stand under
/// each other, each with its word.
struct DetailButtons<More: View>: View {
    let title: String
    let canPlay: Bool
    /// The page is gathering the songs a press asked for: dots stand in Play's icon and neither button answers.
    var isPreparing = false
    let play: @MainActor (Int?, Bool) -> Void
    @ViewBuilder let more: More
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.detailAlignment) private var alignment
    @ScaledMetric(relativeTo: .body) private var textSize = 17

    /// Beside a cover Play is no wider than its words need. Stretched over a tablet's page it was most of what one saw.
    private var playWidth: CGFloat? {
        guard !dynamicTypeSize.isAccessibilitySize, !showsSideColumn else { return nil }
        return widePage != nil || isPhoneLandscape ? 240 : nil
    }

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        GlassEffectContainer(spacing: 12) {
            layout {
                Button {
                    play(nil, true)
                } label: {
                    DetailButtonLabel(text: String(localized: "Shuffle"), systemImage: "shuffle")
                }
                .detailButton()
                .disabled(!canPlay || isPreparing)
                .accessibilityLabel("Shuffle \(title)")
                // First in the row, but Play is what a page is opened for.
                .accessibilitySortPriority(-1)

                Button {
                    // From the top, without naming the first song: offline a named song that isn't on the phone
                    // plays nothing, and Play did nothing for an album whose first song wasn't downloaded.
                    play(nil, false)
                } label: {
                    HStack(spacing: 8) {
                        if isPreparing {
                            LoadingDots(size: .small, color: SongbirdColor.onAccent)
                                .accessibilityHidden(true)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.system(size: textSize * 0.94, weight: .bold))
                                .accessibilityHidden(true)
                        }
                        Text("Play")
                    }
                    .font(.system(size: textSize, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: DetailButtonLabelSize.side)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                // One accent with its own text color, as the swipe pills and the All chip have.
                .tint(SongbirdColor.accent)
                .foregroundStyle(SongbirdColor.onAccent)
                .frame(maxWidth: playWidth ?? .infinity)
                .disabled(!canPlay || isPreparing)
                .accessibilityLabel("Play \(title)")
                .accessibilityValue(isPreparing ? String(localized: "Loading songs") : "")

                more
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
    }
}

extension DetailButtons where More == EmptyView {
    init(
        title: String, canPlay: Bool, isPreparing: Bool = false, play: @escaping @MainActor (Int?, Bool) -> Void
    ) {
        self.init(title: title, canPlay: canPlay, isPreparing: isPreparing, play: play) { EmptyView() }
    }
}

/// What a button of that row shows: its symbol, and where the row is stacked its word too.
struct DetailButtonLabel<Symbol: View>: View {
    let text: String
    @ViewBuilder let symbol: Symbol
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            HStack(spacing: 10) {
                symbol
                Text(text)
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity)
        } else {
            symbol.frame(width: DetailButtonLabelSize.side, height: DetailButtonLabelSize.side)
        }
    }
}

enum DetailButtonLabelSize {
    /// The room for a symbol in a round button; the system's glass adds its margin around it.
    static let side: CGFloat = 22
}

extension DetailButtonLabel where Symbol == DetailButtonSymbol {
    init(text: String, systemImage: String) {
        self.init(text: text) { DetailButtonSymbol(name: systemImage) }
    }
}

struct DetailButtonSymbol: View {
    let name: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Image(systemName: name)
            .font(dynamicTypeSize.isAccessibilitySize ? .body.weight(.semibold) : .system(size: 18, weight: .semibold))
    }
}

extension View {
    /// The system's glass around one of those buttons: a circle in the row, a capsule where they are stacked.
    func detailButton() -> some View { modifier(DetailButtonGlass()) }
}

private struct DetailButtonGlass: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            .buttonStyle(.glass)
            .buttonBorderShape(dynamicTypeSize.isAccessibilitySize ? .capsule : .circle)
            .tint(nil)
    }
}
