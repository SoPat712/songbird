import DesignSystem
import SwiftUI

/// This iPhone's storage as one bar with a legend: Songbird's parts, other apps, then free space.
struct StorageBarCard: View {
    struct Segment {
        let title: String
        let bytes: Int64
        let color: Color
    }

    let headline: String
    let segments: [Segment]
    let freeBytes: Int64
    let capacityBytes: Int64
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    /// The narrowest a legend column gets, growing with the text: a fixed 96 points split "Downloads" and
    /// "Library" mid-word at accessibility sizes.
    @ScaledMetric(relativeTo: .caption) private var legendColumn: CGFloat = 96
    @ScaledMetric(relativeTo: .caption) private var legendMark: CGFloat = 8

    private static let otherAppsColor = Color.white.opacity(0.35)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                Text(headline)
                    .font(.headline.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(DownloadsSettingsFormatting.bytes(freeBytes)) free")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            GeometryReader { geometry in
                // Empty parts take no room; a 2 pt gap keeps neighbors apart.
                let parts = (segments + [Segment(title: "", bytes: bar.otherBytes, color: Self.otherAppsColor)])
                    .enumerated().filter { $0.element.bytes > 0 }
                let width = max(0, geometry.size.width - CGFloat(parts.count) * 2)
                HStack(spacing: 2) {
                    ForEach(parts.indices, id: \.self) { index in
                        segmentFill(parts[index].element.color, index: parts[index].offset)
                            .frame(width: width * bar.fraction(parts[index].element.bytes))
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 10)
            .background(.white.opacity(0.14))
            .clipShape(.rect(cornerRadius: SongbirdRadius.mark))
            .padding(.top, 10)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Device storage")
            .accessibilityValue(bar.accessibilityValue)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { legendItems }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: legendColumn), spacing: 14, alignment: .leading)],
                    alignment: .leading, spacing: 6
                ) { legendItems }
            }
            .padding(.top, 8)
            .accessibilityHidden(true)
        }
        .padding(14)
        .settingsSurface()
    }

    private var bar: StorageBar {
        StorageBar(
            parts: segments.map { StorageBar.Part(title: $0.title, bytes: $0.bytes) },
            freeBytes: freeBytes, capacityBytes: capacityBytes
        )
    }

    @ViewBuilder
    private var legendItems: some View {
        ForEach(segments.indices, id: \.self) { index in
            legend(segments[index].title, color: segments[index].color, index: index)
        }
        legend(String(localized: "Other apps"), color: Self.otherAppsColor, index: segments.count)
    }

    private func legend(_ title: String, color: Color, index: Int) -> some View {
        HStack(spacing: 5) {
            if differentiateWithoutColor {
                segmentFill(color, index: index)
                    .frame(width: legendMark * 2.25, height: legendMark * 1.25)
                    .clipShape(.rect(cornerRadius: 2))
            } else {
                Circle().fill(color).frame(width: legendMark, height: legendMark)
            }
            Text(title).font(.caption)
        }
        .foregroundStyle(.secondaryText)
    }

    private func segmentFill(_ color: Color, index: Int) -> some View {
        color.overlay {
            if differentiateWithoutColor {
                StorageSegmentPattern(index: index)
                    .stroke(.white.opacity(0.9), lineWidth: 1)
                    .clipped()
            }
        }
    }
}

/// Matching patterns keep each category recognizable even when earlier parts are empty.
private struct StorageSegmentPattern: Shape {
    let index: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch index % 5 {
        case 0, 4:
            for x in stride(from: rect.minX - rect.height, through: rect.maxX, by: 6) {
                let rises = index % 5 == 0
                path.move(to: CGPoint(x: x, y: rises ? rect.maxY : rect.minY))
                path.addLine(to: CGPoint(x: x + rect.height, y: rises ? rect.minY : rect.maxY))
            }
        case 1:
            for y in stride(from: rect.minY + 2, through: rect.maxY, by: 4) {
                for x in stride(from: rect.minX + 2, through: rect.maxX, by: 4) {
                    path.addEllipse(in: CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        case 2:
            for y in stride(from: rect.minY + 2, through: rect.maxY, by: 4) {
                path.move(to: CGPoint(x: rect.minX, y: y))
                path.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
        default:
            for x in stride(from: rect.minX + 2, through: rect.maxX, by: 4) {
                path.move(to: CGPoint(x: x, y: rect.minY))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))
            }
        }
        return path
    }
}
