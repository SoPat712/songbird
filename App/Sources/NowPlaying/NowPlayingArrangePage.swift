import DesignSystem
import SongbirdModels
import SwiftUI

/// The player of a phone on its side while the listener arranges it: ready-made layouts and what to show, beside the
/// page itself, which the stage draws smaller. Every change is on the page at once.
struct NowPlayingArranging: ViewModifier {
    let isOn: Bool
    @Binding var settings: NowPlayingSidewaysSettings
    let geometry: NowPlayingStageGeometry
    /// The small buttons there is a use for.
    let buttons: [NowPlayingSmallButton]
    let track: PlayableTrack?
    let palette: ArtworkPalette
    let onDone: () -> Void
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) {
                if isOn {
                    NowPlayingArrangeChoices(
                        settings: $settings, geometry: geometry, page: geometry.arrangedPage, buttons: buttons,
                        track: track,
                        palette: palette, onDone: onDone
                    )
                    .foregroundStyle(palette.primaryText)
                    .transition(.opacity)
                    .accessibilityAction(.escape) { onDone() }
                }
            }
            .task(id: coverForPictures) { await warmPictures() }
    }

    /// The cover the small pictures of the layouts show, while the phone lies on its side.
    private var coverForPictures: URL? {
        geometry.isSideways
            ? ArtworkPipeline.shared.currentCover(track?.artworkURL, item: track?.coverItem) : nil
    }

    /// Has the cover ready at the pictures' sizes. No other view asks for it that small, so the pictures came in with
    /// a shimmer and faded to the cover while the page was shrinking.
    private func warmPictures() async {
        guard let url = coverForPictures, geometry.size.width > 0,
            // The phone may only just have been turned.
            (try? await Task.sleep(for: .milliseconds(600))) != nil
        else { return }
        let scale = NowPlayingArrangementPicture.width / geometry.size.width * displayScale
        for width in Set(geometry.readyLayouts.map { geometry.placement($0, settings, buttons).cover.width }) {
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

/// What can be chosen, beside the page and under it. A view of its own, so that the player's type, which Swift puts
/// together as the player first opens, holds only its name.
private struct NowPlayingArrangeChoices: View {
    @Binding var settings: NowPlayingSidewaysSettings
    let geometry: NowPlayingStageGeometry
    /// Where the smaller page is.
    let page: CGRect
    let buttons: [NowPlayingSmallButton]
    let track: PlayableTrack?
    let palette: ArtworkPalette
    let onDone: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            tray
                .frame(width: page.width, height: NowPlayingStageGeometry.arrangeTrayHeight)
                .offset(x: page.minX, y: page.maxY + 12)
            panel
                .frame(
                    width: NowPlayingStageGeometry.arrangePanelWidth,
                    height: geometry.size.height - geometry.bottomInset
                )
                .offset(
                    x: geometry.size.width - geometry.arrangePanelMargin - NowPlayingStageGeometry.arrangePanelWidth)
        }
    }

    private var tray: some View {
        HStack(spacing: 8) {
            Button {
                settings.resizeLyrics(by: -0.1)
            } label: {
                Text(verbatim: "A").font(.system(size: 14, weight: .semibold))
            }
            .disabled(settings.layout.lyricsSize <= NowPlayingSidewaysSettings.lyricsSizes.lowerBound)
            .accessibilityLabel("Smaller lyrics")
            Button {
                settings.resizeLyrics(by: 0.1)
            } label: {
                Text(verbatim: "A").font(.system(size: 21, weight: .semibold))
            }
            .disabled(settings.layout.lyricsSize >= NowPlayingSidewaysSettings.lyricsSizes.upperBound)
            .accessibilityLabel("Larger lyrics")
            Button("Swap Sides") { settings.layout.coverIsLeading.toggle() }
            Button("Done", action: onDone)
                .buttonStyle(NowPlayingArrangeButtonStyle(isOn: true, palette: palette, cornerRadius: 22, inset: 22))
        }
        .buttonStyle(NowPlayingArrangeButtonStyle(isOn: false, palette: palette, cornerRadius: 22, inset: 16))
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
    }

    private var panel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Layouts").modifier(NowPlayingArrangeHeading(palette: palette))
                pairs(geometry.readyLayouts) { ready in
                    let isOn = settings.uses(ready, on: geometry)
                    Button {
                        settings.use(ready, on: geometry)
                    } label: {
                        VStack(spacing: 5) {
                            NowPlayingArrangementPicture(
                                placement: geometry.placement(ready, settings, buttons), size: geometry.size,
                                track: track, palette: palette)
                            Text(title(ready))
                        }
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(NowPlayingArrangeButtonStyle(isOn: isOn, palette: palette, cornerRadius: 14, inset: 6))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
                Text("Show").modifier(NowPlayingArrangeHeading(palette: palette)).padding(.top, 4)
                pairs(switches, id: \.title) { item in
                    Button(item.title, action: item.toggle)
                        .buttonStyle(
                            NowPlayingArrangeButtonStyle(isOn: item.isOn, palette: palette, cornerRadius: 14, inset: 6)
                        )
                        .accessibilityAddTraits(item.isOn ? .isSelected : [])
                }
            }
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.vertical, 12)
            .frame(minHeight: geometry.size.height - geometry.bottomInset)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func pairs<Item: Hashable>(
        _ items: [Item], @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View {
        pairs(items, id: \.self, content: content)
    }

    private func pairs<Item, ID: Hashable>(
        _ items: [Item], id: KeyPath<Item, ID>, @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
            ForEach(items, id: id) { content($0) }
        }
    }

    private struct Switch {
        let title: String
        let isOn: Bool
        let toggle: () -> Void
    }

    private var switches: [Switch] {
        [
            Switch(title: String(localized: "Times"), isOn: settings.showsTimes) { settings.showsTimes.toggle() },
            Switch(title: String(localized: "Quality"), isOn: settings.showsQuality) {
                settings.showsQuality.toggle()
            },
        ]
            + buttons.map { button in
                Switch(title: title(button), isOn: !settings.hides(button)) { settings.toggle(button) }
            }
    }

    private func title(_ button: NowPlayingSmallButton) -> String {
        switch button {
        case .playOn: String(localized: "AirPlay")
        case .karaoke: String(localized: "Karaoke")
        case .translate: String(localized: "Translate")
        case .sleepTimer: String(localized: "Sleep Timer")
        }
    }

    private func title(_ ready: NowPlayingReadyLayout) -> String {
        switch ready {
        case .balanced: String(localized: "Balanced")
        case .bigLyrics: String(localized: "Big Lyrics")
        case .cleanCover: String(localized: "Clean Cover")
        case .sidePanel: String(localized: "Side Panel")
        }
    }
}

extension NowPlayingStageGeometry {
    static let arrangingSpring: TimeInterval = 0.4
    fileprivate static let arrangePanelWidth: CGFloat = 232
    fileprivate static let arrangeTrayHeight: CGFloat = 44
    /// A phone's page ends short of the screen's edge, at the camera; an iPad's doesn't.
    fileprivate var arrangePanelMargin: CGFloat { isTablet ? 20 : 0 }

    /// Where the page is while it is arranged: as large as the room beside the choices allows, in the middle of it.
    var arrangedPage: CGRect {
        let room = CGSize(
            width: size.width - Self.arrangePanelWidth - arrangePanelMargin - 28,
            height: size.height - bottomInset - Self.arrangeTrayHeight - 32)
        let scale = min(room.width / max(1, size.width), room.height / max(1, size.height))
        let small = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(
            x: 8 + (room.width - small.width) / 2, y: 10 + (room.height - small.height) / 2, width: small.width,
            height: small.height)
    }

    /// An iPad held upright has one arrangement, with the big cover or without it.
    fileprivate var readyLayouts: [NowPlayingReadyLayout] {
        isStacked ? [.balanced, .bigLyrics] : NowPlayingReadyLayout.allCases
    }

    /// Where a ready-made layout really puts everything on this phone.
    fileprivate func placement(
        _ ready: NowPlayingReadyLayout, _ settings: NowPlayingSidewaysSettings, _ buttons: [NowPlayingSmallButton]
    ) -> NowPlayingStagePlacement {
        var used = settings
        used.use(ready, on: self)
        var geometry = self
        geometry.sidewaysLayout = used.layout
        geometry.smallButtonCount = buttons.count { !used.hides($0) }
        return geometry.placement(used.hidesCover ? .full : .half)
    }
}

private struct NowPlayingArrangeHeading: ViewModifier {
    let palette: ArtworkPalette

    func body(content: Content) -> some View {
        content
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.primaryText.dimmed(0.76))
            .accessibilityAddTraits(.isHeader)
    }
}

private struct NowPlayingArrangeButtonStyle: ButtonStyle {
    let isOn: Bool
    let palette: ArtworkPalette
    let cornerRadius: CGFloat
    let inset: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isTray = cornerRadius > 20
        configuration.label
            .padding(.horizontal, inset)
            .frame(maxWidth: isTray ? nil : .infinity, minHeight: isTray ? 44 : 38)
            .foregroundStyle(isOn ? palette.background : palette.primaryText)
            .background(
                palette.primaryText.opacity(isOn ? 1 : 0.13), in: .rect(cornerRadius: cornerRadius, style: .continuous)
            )
            .contentShape(.rect(cornerRadius: cornerRadius))
            .opacity(configuration.isPressed ? 0.7 : isEnabled ? 1 : 0.4)
    }
}

/// A layout in small, with the song's own cover.
private struct NowPlayingArrangementPicture: View {
    let placement: NowPlayingStagePlacement
    /// The page's.
    let size: CGSize
    let track: PlayableTrack?
    let palette: ArtworkPalette

    static let width: CGFloat = 88

    var body: some View {
        let scale = Self.width / size.width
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
        .frame(width: Self.width, height: (size.height * scale).rounded())
        .clipShape(.rect(cornerRadius: 7, style: .continuous))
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
