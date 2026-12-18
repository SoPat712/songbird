import CoreGraphics
import DesignSystem
import SwiftUI

private struct AmbientBackgroundPreview: View {
    let isDark: Bool
    var motionEnabled = true
    var foliageCover = false
    @State private var cover: CGImage?

    var body: some View {
        Group {
            if let cover {
                AmbientBackground(previewCover: cover, palette: palette, motionEnabled: motionEnabled)
            } else {
                palette.background
            }
        }
        .task {
            let dark = isDark
            let foliage = foliageCover
            let image = await Task.detached(priority: .utility) {
                AmbientPreviewCover.draw(isDark: dark, foliage: foliage)
            }.value
            guard !Task.isCancelled else { return }
            cover = image
        }
        .preferredColorScheme(.dark)
    }

    private var palette: ArtworkPalette {
        ArtworkPalette(
            background: foliageCover
                ? Color(red: 0.12, green: 0.24, blue: 0.06)
                : isDark ? Color(red: 0.07, green: 0.16, blue: 0.22) : Color(red: 0.87, green: 0.68, blue: 0.52),
            primaryText: isDark ? .white : Color(red: 0.05, green: 0.05, blue: 0.05),
            secondaryText: isDark ? .white.opacity(0.7) : .black.opacity(0.6),
            isDark: isDark
        ).nowPlaying
    }
}

private enum AmbientPreviewCover {
    static func draw(isDark: Bool, foliage: Bool) -> CGImage? {
        let side = 192
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        if foliage {
            context.setFillColorSpace(space)
            context.setFillColor([0.01, 0.025, 0.02, 1])
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor([0.09, 0.29, 0.035, 1])
            context.fillEllipse(in: CGRect(x: -20, y: 24, width: 150, height: 200))
            context.setFillColor([0.16, 0.45, 0.055, 1])
            context.fillEllipse(in: CGRect(x: 24, y: 100, width: 106, height: 70))
            context.setFillColor([0.83, 0.57, 0.10, 1])
            context.fill(CGRect(x: 122, y: 32, width: 46, height: 105))
            context.setFillColor([0.98, 0.76, 0.25, 1])
            context.fillEllipse(in: CGRect(x: 113, y: 105, width: 62, height: 32))
            return context.makeImage()
        }
        let base: [CGFloat] = isDark ? [0.025, 0.075, 0.16, 1] : [0.91, 0.72, 0.55, 1]
        let ribbon: [CGFloat] = isDark ? [0.06, 0.54, 0.55, 1] : [0.73, 0.21, 0.31, 1]
        let disc: [CGFloat] = isDark ? [0.52, 0.24, 0.64, 1] : [0.99, 0.92, 0.76, 1]
        context.setFillColorSpace(space)
        context.setFillColor(base)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(ribbon)
        context.saveGState()
        context.translateBy(x: 96, y: 96)
        context.rotate(by: -.pi / 5)
        context.fill(CGRect(x: -160, y: -24, width: 320, height: 64))
        context.restoreGState()
        context.setFillColor(disc)
        context.fillEllipse(in: CGRect(x: 102, y: 104, width: 104, height: 104))
        context.setFillColor(isDark ? [0.02, 0.13, 0.21, 1] : [0.93, 0.49, 0.28, 1])
        context.fill(CGRect(x: 0, y: 0, width: 52, height: 126))
        return context.makeImage()
    }
}

#Preview("Light cover") {
    AmbientBackgroundPreview(isDark: false)
}

#Preview("Dark cover") {
    AmbientBackgroundPreview(isDark: true)
}

#Preview("Reduce Motion") {
    AmbientBackgroundPreview(isDark: true, motionEnabled: false)
}

#Preview("Green and gold · dark") {
    AmbientBackgroundPreview(isDark: true, foliageCover: true)
}

#Preview("Green and gold · light") {
    AmbientBackgroundPreview(isDark: false, foliageCover: true)
}

#Preview("Green and gold · still") {
    AmbientBackgroundPreview(isDark: true, motionEnabled: false, foliageCover: true)
}

#Preview("Green and gold · iPad", traits: .fixedLayout(width: 1_194, height: 834)) {
    AmbientBackgroundPreview(isDark: true, foliageCover: true)
}

#if DEBUG
/// `fixture-beat-colors`: every way of answering the beat with colors, one row each, on two made-up covers, all
/// following one beat, to compare side by side on the simulator.
public struct AmbientBeatColorsBoard: View {
    private let levels: any AmbientLevelSource
    @State private var covers: [CGImage] = []

    public init(levels: any AmbientLevelSource) {
        self.levels = levels
    }

    public var body: some View {
        VStack(spacing: 2) {
            ForEach(AmbientBeatColors.allCases, id: \.self) { colors in
                HStack(spacing: 2) {
                    ForEach(Array(covers.enumerated()), id: \.offset) { index, cover in
                        AmbientBackground(
                            previewCover: cover, palette: Self.palette(foliage: index == 1), motionEnabled: true,
                            levels: levels, beatColors: colors
                        )
                        .clipped()
                    }
                }
                .overlay(alignment: .topLeading) {
                    Text(colors.rawValue)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(.black.opacity(0.5))
                }
            }
        }
        .background(.black)
        .task {
            covers = await Task.detached(priority: .utility) {
                [
                    AmbientPreviewCover.draw(isDark: true, foliage: false),
                    AmbientPreviewCover.draw(isDark: true, foliage: true),
                ]
                .compactMap { $0 }
            }.value
        }
        .preferredColorScheme(.dark)
    }

    private static func palette(foliage: Bool) -> ArtworkPalette {
        ArtworkPalette(
            background: foliage ? Color(red: 0.12, green: 0.24, blue: 0.06) : Color(red: 0.07, green: 0.16, blue: 0.22),
            primaryText: .white, secondaryText: .white.opacity(0.7), isDark: true
        ).nowPlaying
    }
}
#endif
