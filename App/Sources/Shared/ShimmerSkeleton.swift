import DesignSystem
import SwiftUI

/// Content-shaped placeholders for screens without a saved response yet. Each row takes a reveal slot,
/// so the content replacing it can take over row by row (`PlaceholderReveal`).
struct ShimmerSkeleton: View {
    enum Layout: Equatable {
        case rows, artists, albumTracks, grid
    }

    var layout: Layout = .rows
    var count = 6
    var showsTitle = true
    var artworkSize: CGFloat = 44
    var artworkCornerRadius: CGFloat = SongbirdRadius.coverRow
    var rowVerticalPadding: CGFloat = 7
    var tint: Color = Color(.systemGray5)
    /// How strongly the shapes are drawn. A see-through placeholder passes an opaque `tint` and its strength here:
    /// the highlight is cut out by the shapes' own alpha, so a translucent tint also erased the shine.
    var fillOpacity: Double = 1
    /// The slot of the first shape, for skeletons that follow other placeholder rows.
    var firstSlot = 0
    /// How a grid's covers are laid out, and the width they share; without one it has the fewest columns.
    var covers = CoverLayout.large
    var width: CGFloat = 0
    /// How many rows stand in on a wide page, which shows more of them; none for the usual `count`.
    var wideCount: Int?
    /// The rows will be ones that open a page, which stand side by side on a wide page (`OpeningRows`).
    var opensPages = false
    @Environment(\.widePage) private var widePage
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var titleHeight: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var subtitleHeight: CGFloat = 12

    private var firstRowSlot: Int { firstSlot + (showsTitle ? 1 : 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: layout == .grid ? 14 : 0) {
            if showsTitle {
                bar(width: 150, height: 22)
                    .padding(.bottom, 12)
                    .revealSlot(firstSlot)
            }
            if layout == .grid {
                LazyVGrid(
                    columns: covers.columns(
                        width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize),
                    alignment: .leading, spacing: covers.rowSpacing
                ) {
                    ForEach(0..<count, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 5) {
                            RoundedRectangle(cornerRadius: SongbirdRadius.cover)
                                .fill(tint)
                                .aspectRatio(1, contentMode: .fit)
                            bar(width: 110, height: titleHeight)
                            bar(width: 80, height: subtitleHeight)
                        }
                        .revealSlot(firstRowSlot + index)
                    }
                }
            } else if opensPages, widePage != nil {
                OpeningRows { rows }
            } else {
                rows
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .shimmering(fillOpacity: fillOpacity)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }

    private var rows: some View {
        ForEach(0..<(widePage == nil ? count : wideCount ?? count), id: \.self) { index in
            ShimmerSkeletonRow(
                layout: layout, index: index, artworkSize: artworkSize,
                artworkCornerRadius: artworkCornerRadius, verticalPadding: rowVerticalPadding, tint: tint
            )
            .revealSlot(firstRowSlot + index)
        }
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        ShimmerSkeletonBar(width: width, height: height, tint: tint)
    }
}

extension ShimmerSkeleton {
    /// A page of covers in the listener's own layout, rows included.
    init(covers: CoverLayout, width: CGFloat, isAccessibilitySize: Bool) {
        self.init(
            layout: covers == .list ? .rows : .grid,
            count: covers.placeholderCount(width: width, isAccessibilitySize: isAccessibilitySize), showsTitle: false,
            artworkSize: 48, rowVerticalPadding: 6, covers: covers, width: width)
    }
}

/// One placeholder row, sized like the row that replaces it: a song row by default, an artist row
/// (`.artists`) or an album track (`.albumTracks`).
struct ShimmerSkeletonRow: View {
    var layout: ShimmerSkeleton.Layout = .rows
    var index = 0
    var artworkSize: CGFloat = 44
    var artworkCornerRadius: CGFloat = SongbirdRadius.coverRow
    var verticalPadding: CGFloat = 7
    var tint: Color = Color(.systemGray5)
    /// For rows shorter or taller than the layout's usual row.
    var minHeight: CGFloat?
    @ScaledMetric(relativeTo: .body) private var titleHeight: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var subtitleHeight: CGFloat = 12

    var body: some View {
        HStack(spacing: layout == .artists ? 14 : 12) {
            if layout == .albumTracks {
                ShimmerSkeletonBar(width: 18, height: subtitleHeight, tint: tint)
                    .frame(width: 18)
            } else {
                RoundedRectangle(cornerRadius: layout == .artists ? 26 : artworkCornerRadius)
                    .fill(tint)
                    .frame(width: layout == .artists ? 52 : artworkSize, height: layout == .artists ? 52 : artworkSize)
            }
            VStack(alignment: .leading, spacing: 5) {
                ShimmerSkeletonBar(width: index.isMultiple(of: 2) ? 170 : 130, height: titleHeight, tint: tint)
                ShimmerSkeletonBar(width: 100, height: subtitleHeight, tint: tint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Album tracks and artists keep their real rows' heights, so the swap doesn't shift them.
        .padding(.vertical, layout == .albumTracks ? 6 : verticalPadding)
        .frame(minHeight: minHeight ?? (layout == .albumTracks ? 54 : layout == .artists ? 66 : 58))
    }
}

struct ShimmerSkeletonBar: View {
    let width: CGFloat
    let height: CGFloat
    var tint: Color = Color(.systemGray5)

    var body: some View {
        RoundedRectangle(cornerRadius: SongbirdRadius.mark)
            .fill(tint)
            .frame(maxWidth: width)
            .frame(height: height)
    }
}

private struct ShimmerModifier: ViewModifier {
    var fillOpacity: Double = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
                .opacity(fillOpacity * ShimmerPulse.strength)
                .mask { OnScreenOnly { ShimmerPulse() } }
        } else {
            content
                .opacity(fillOpacity)
                .overlay {
                    OnScreenOnly { ShimmerBand() }
                        .mask(content)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
    }
}

/// The breathing of placeholder shapes with Reduce Motion, between 0.7 and 0.9 of their own strength.
private struct ShimmerPulse: View {
    static let strength = 0.9
    @State private var isBright = false

    var body: some View {
        Color.black
            .opacity(isBright ? 1 : 0.7 / Self.strength)
            .animation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true), value: isBright)
            .onAppear { isBright = true }
    }
}

/// The highlight that crosses placeholder shapes again and again.
private struct ShimmerBand: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var hasCrossed = false

    /// A highlight that rises and falls on a smooth (cosine) curve instead of straight ramps, so its edges
    /// have no visible start.
    static func softBand(peak: Double) -> [Gradient.Stop] {
        (0...8).map { step in
            let location = Double(step) / 8
            let rise = (1 - cos(location * 2 * .pi)) / 2
            return Gradient.Stop(color: .white.opacity(peak * rise), location: location)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let tilt = Angle.degrees(20)
            let band = min(size.width * 0.6, 280)
            // Tall enough to cover the whole height once tilted.
            let length = (size.height + band * sin(tilt.radians)) / cos(tilt.radians)
            // How far the tilted band reaches sideways from its center. It starts and ends that far
            // past the edges, so each sweep fades in from nothing and the loop restarts unseen; a
            // tall list's tilted band used to start already over the rows and pop in.
            let reach = (band * cos(tilt.radians) + length * sin(tilt.radians)) / 2
            LinearGradient(
                stops: Self.softBand(peak: colorScheme == .dark ? 0.16 : 0.5),
                startPoint: .leading, endPoint: .trailing
            )
            .frame(width: band, height: length)
            .rotationEffect(tilt)
            .position(x: hasCrossed ? size.width + reach : -reach, y: size.height / 2)
        }
        .animation(.linear(duration: 1.6).repeatForever(autoreverses: false), value: hasCrossed)
        .onAppear { hasCrossed = true }
    }
}

extension View {
    /// Sweeps a soft highlight over placeholder shapes, or pulses when Reduce Motion is enabled.
    func shimmering(fillOpacity: Double = 1) -> some View {
        modifier(ShimmerModifier(fillOpacity: fillOpacity))
    }
}

#Preview("Loading rows") {
    ShimmerSkeleton().padding(20)
}

#Preview("Loading tiles · Dark") {
    ShimmerSkeleton(layout: .grid, count: 4).padding(20).preferredColorScheme(.dark)
}
