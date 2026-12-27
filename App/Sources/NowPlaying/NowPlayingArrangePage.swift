import DesignSystem
import SongbirdModels
import SwiftUI

/// The player of a phone on its side, or of an iPad, while the listener arranges it: one row of choices under the page
/// itself, which the stage draws a little smaller. Every change is on the page at once.
struct NowPlayingArranging: ViewModifier {
    let isOn: Bool
    @Binding var settings: NowPlayingSidewaysSettings
    let geometry: NowPlayingStageGeometry
    /// How many small buttons there is a use for, also where the page's own layout has them in the menu.
    let smallButtonCount: Int
    let track: PlayableTrack?
    let palette: ArtworkPalette
    let onDone: () -> Void
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) {
                if isOn {
                    NowPlayingArrangeChoices(
                        settings: $settings, geometry: geometry, smallButtonCount: smallButtonCount, track: track,
                        palette: palette, onDone: onDone
                    )
                    .foregroundStyle(palette.primaryText)
                    .transition(.opacity)
                    .accessibilityAction(.escape) { onDone() }
                }
            }
            .task(id: coverForPictures) { await warmPictures() }
    }

    /// The cover the small pictures of the layouts show, where there are layouts to choose from.
    private var coverForPictures: URL? {
        geometry.isSideways && !geometry.readyLayouts.isEmpty
            ? ArtworkPipeline.shared.currentCover(track?.artworkURL, item: track?.coverItem) : nil
    }

    /// Has the cover ready at the pictures' sizes. No other view asks for it that small, so the pictures came in with
    /// a shimmer and faded to the cover while the page was shrinking.
    private func warmPictures() async {
        guard let url = coverForPictures, geometry.size.width > 0,
            // The phone may only just have been turned.
            (try? await Task.sleep(for: .milliseconds(600))) != nil
        else { return }
        let scale = geometry.arrangementPicture.width / geometry.size.width * displayScale
        for width in Set(geometry.readyLayouts.map { geometry.placement($0, settings, smallButtonCount).cover.width }) {
            ArtworkPipeline.shared.warm(url, pixelSize: Int((width * scale).rounded(.up)))
        }
    }
}

/// Shrinks what lies over the stage without being one of its pieces, together with the page.
struct NowPlayingShrinksWithPage: ViewModifier {
    let isOn: Bool
    let geometry: NowPlayingStageGeometry

    func body(content: Content) -> some View {
        let page = geometry.arrangedPage
        content
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .scaleEffect(isOn ? page.width / max(1, geometry.size.width) : 1, anchor: .topLeading)
            .offset(x: isOn ? page.minX : 0, y: isOn ? page.minY : 0)
    }
}

/// What can be chosen, in one row under the page. A view of its own, so that the player's type, which Swift puts
/// together as the player first opens, holds only its name.
private struct NowPlayingArrangeChoices: View {
    @Binding var settings: NowPlayingSidewaysSettings
    let geometry: NowPlayingStageGeometry
    let smallButtonCount: Int
    let track: PlayableTrack?
    let palette: ArtworkPalette
    let onDone: () -> Void

    var body: some View {
        let room = geometry.arrangeRow
        // On the smallest phones, and with larger text, the buttons stand closer together before any word gets smaller.
        ViewThatFits(in: .horizontal) {
            row(spacing: 10, inset: 18)
            row(spacing: 6, inset: 12)
        }
        .frame(width: room.width, height: room.height)
        .offset(x: room.minX, y: room.minY)
        // The row is no higher than this, and a phone has no width for larger words.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func row(spacing: CGFloat, inset: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(geometry.readyLayouts, id: \.self) { ready in
                let isOn = settings.readyLayout == ready
                Button {
                    settings.use(ready, on: geometry)
                } label: {
                    HStack(spacing: spacing) {
                        NowPlayingArrangementPicture(
                            placement: geometry.placement(ready, settings, smallButtonCount), page: geometry.size,
                            size: geometry.arrangementPicture, track: track, palette: palette)
                        Text(title(ready))
                    }
                }
                .buttonStyle(NowPlayingArrangeButtonStyle(isOn: isOn, palette: palette, inset: inset))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
            Button("Swap Sides") { settings.layout.coverIsLeading.toggle() }
            Button {
                settings.resizeLyrics(by: -0.1)
            } label: {
                Text(verbatim: "A").font(.system(size: 15, weight: .semibold))
            }
            .disabled(settings.layout.lyricsSize <= NowPlayingSidewaysSettings.lyricsSizes.lowerBound)
            .accessibilityLabel("Smaller lyrics")
            Button {
                settings.resizeLyrics(by: 0.1)
            } label: {
                Text(verbatim: "A").font(.system(size: 23, weight: .semibold))
            }
            .disabled(settings.layout.lyricsSize >= NowPlayingSidewaysSettings.lyricsSizes.upperBound)
            .accessibilityLabel("Larger lyrics")
            Button("Done", action: onDone)
                .buttonStyle(NowPlayingArrangeButtonStyle(isOn: true, palette: palette, inset: inset))
        }
        .buttonStyle(NowPlayingArrangeButtonStyle(isOn: false, palette: palette, inset: inset))
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private func title(_ ready: NowPlayingReadyLayout) -> String {
        switch ready {
        case .balanced where geometry.isTablet: String(localized: "Along the Bottom")
        case .balanced: String(localized: "On Cover")
        case .sidePanel: String(localized: "Under Cover")
        }
    }
}

extension NowPlayingStageGeometry {
    /// The size of a layout's picture on its button: the page's shape, with a margin over and under it.
    fileprivate var arrangementPicture: CGSize {
        let scale = min(
            (isTablet ? 64 : 52) / max(1, size.width), (arrangeRow.height - 16) / max(1, size.height))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// Where a ready-made layout really puts everything on this page.
    fileprivate func placement(
        _ ready: NowPlayingReadyLayout, _ settings: NowPlayingSidewaysSettings, _ smallButtonCount: Int
    ) -> NowPlayingStagePlacement {
        var used = settings
        used.use(ready, on: self)
        var geometry = self
        geometry.sidewaysLayout = used.layout
        geometry.smallButtonCount = smallButtonCount
        return geometry.placement(.half)
    }
}

private struct NowPlayingArrangeButtonStyle: ButtonStyle {
    let isOn: Bool
    let palette: ArtworkPalette
    let inset: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, inset)
            .frame(minWidth: 44, maxHeight: .infinity)
            .foregroundStyle(isOn ? palette.background : palette.primaryText)
            .background(palette.primaryText.opacity(isOn ? 1 : 0.13), in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.7 : isEnabled ? 1 : 0.4)
    }
}

/// A layout in small, with the song's own cover.
private struct NowPlayingArrangementPicture: View {
    let placement: NowPlayingStagePlacement
    /// The page's own size.
    let page: CGSize
    let size: CGSize
    let track: PlayableTrack?
    let palette: ArtworkPalette

    var body: some View {
        let scale = size.width / max(1, page.width)
        let cover = placement.cover.applying(CGAffineTransform(scaleX: scale, y: scale))
        ZStack {
            palette.background
            ArtworkImage(url: track?.artworkURL, item: track?.coverItem, cornerRadius: 2)
                .mask {
                    LinearGradient(
                        colors: [.black, .black.opacity(1 - placement.coverShade)],
                        startPoint: UnitPoint(x: 0.5, y: 0.44), endPoint: UnitPoint(x: 0.5, y: 0.8))
                }
                .frame(width: cover.width, height: cover.height)
                .position(x: cover.midX, y: cover.midY)
            Canvas { context, _ in
                context.scaleBy(x: scale, y: scale)
                draw(in: &context)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 5, style: .continuous))
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext) {
        let color = palette.primaryText
        func line(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ opacity: Double) {
            let frame = CGRect(x: x, y: y, width: width, height: height)
            context.fill(Path(roundedRect: frame, cornerRadius: height / 2), with: .color(color.opacity(opacity)))
        }
        func dots(_ frame: CGRect, y: CGFloat, count: Int, side: CGFloat, _ opacity: Double) {
            for index in 0..<count {
                let x = frame.minX + frame.width * (CGFloat(index) + 0.5) / CGFloat(count)
                line(x - side / 2, y - side / 2, side, side, opacity)
            }
        }
        let name = placement.name
        line(name.minX, name.minY + 8, min(170, name.width * 0.6), 15, 1)
        line(name.minX, name.minY + 32, min(110, name.width * 0.4), 10, 0.6)
        let pane = placement.pane
        let step = 46 * max(0.7, placement.lyricsScale)
        let widths: [CGFloat] = [0.82, 0.94, 0.7, 0.88, 0.6]
        for (index, y) in stride(from: pane.minY + 14, to: pane.maxY - 20, by: step).enumerated() {
            line(pane.minX, y, pane.width * widths[index % widths.count], step * 0.42, index == 1 ? 1 : 0.34)
        }
        let controls = placement.controls.frame
        if let plan = placement.controls.plan {
            line(controls.minX + plan.line.minX, controls.minY + plan.line.minY + 5, plan.line.width, 10, 1)
            let large = [-plan.spacing, 0, plan.spacing].map { CGPoint(x: plan.play.x + $0, y: plan.play.y) }
            for middle in large + [plan.lyrics, plan.queue].compactMap(\.self) {
                line(controls.minX + middle.x - 12, controls.minY + middle.y - 12, 24, 24, 1)
            }
        } else if placement.controls.isOneLine {
            dots(
                CGRect(x: controls.minX, y: 0, width: 150, height: 0), y: controls.midY, count: 3, side: 22, 1)
            line(controls.minX + 170, controls.midY - 5, controls.width - 270, 10, 1)
            dots(
                CGRect(x: controls.maxX - 90, y: 0, width: 90, height: 0), y: controls.midY, count: 2, side: 22, 1)
        } else {
            line(controls.minX, controls.minY + 6, controls.width, 10, 1)
            dots(controls, y: controls.maxY - 28, count: 5, side: 26, 1)
        }
        if placement.smallButtons.opacity > 0 {
            dots(placement.smallButtons.frame, y: placement.smallButtons.frame.midY, count: 4, side: 16, 0.7)
        }
    }
}
