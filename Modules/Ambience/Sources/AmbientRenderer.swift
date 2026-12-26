import CoreGraphics
import SwiftUI

struct AmbientAppearance: Equatable, Sendable {
    let fallbackColors: [AmbientColorTreatment.RGB]
    let foregroundLuminance: Double
    let shadeColor: AmbientColorTreatment.RGB
    let dimming: Double
    let legibilityRegion: CGRect

    var isDark: Bool { foregroundLuminance > 0.18 }
    var shade: Color { shadeColor.color }
}

struct AmbientScene: Sendable, Equatable {
    let texture: AmbientTexture?
    let appearance: AmbientAppearance

    /// Two scenes are the same when they draw the same field. The shading and the text's region are laid over the
    /// finished field from the newest appearance alone (`drawLegibility`), so they don't tell scenes apart: the
    /// cover's and Up next's scenes of one song are one scene, and switching between them fades nothing.
    static func == (first: AmbientScene, second: AmbientScene) -> Bool {
        first.appearance.fallbackColors == second.appearance.fallbackColors && first.texture == second.texture
    }
}

typealias AmbientContribution = AmbientBlend<AmbientScene>.Contribution

struct AmbientRenderer: View {
    #if DEBUG
    /// `-SongbirdDebugCanvasLinear`: the earlier 8-bit canvas, to compare frame rates with the deeper one on one build.
    private static let colorMode: ColorRenderingMode =
        ProcessInfo.processInfo.arguments.contains("-SongbirdDebugCanvasLinear") ? .linear : .extendedLinear
    #else
    private static let colorMode: ColorRenderingMode = .extendedLinear
    #endif

    let contributions: [AmbientContribution]
    /// A new scene growing out of the card that stood for its song, in place of the fade in `contributions`.
    var spread: AmbientBlend<AmbientScene>.Spread? = nil
    let appearance: AmbientAppearance
    let phase: TimeInterval
    /// What the beat does to this frame: clouds grow and colors brighten a touch at its height, and with
    /// `AmbientBeatColors` the colors move too.
    let look: AmbientBeatLook
    let grain: CGImage?
    let displayScale: CGFloat
    /// The shape the colors are placed in while the field covers a turning page.
    private var turningShape: CGSize?

    private static let turnReduction: CGFloat = 4

    /// Drawn at a third of the size and enlarged, the field's soft colors look the same and show no more bands. Drawn
    /// whole, it was the most expensive thing on the page: on an iPad it kept the graphics chip 71 percent busy
    /// instead of 44, at 34 frames a second instead of 60, and held 110 MB more.
    /// `-SongbirdDebugFieldReduction 1` draws every pixel, for comparing.
    @MainActor private static let pageReduction: CGFloat = {
        #if DEBUG
        let asked = UserDefaults.standard.double(forKey: "SongbirdDebugFieldReduction")
        if asked >= 1 { return asked }
        #endif
        #if os(iOS)
        return 3
        #else
        return 1
        #endif
    }()

    init(
        contributions: [AmbientContribution], spread: AmbientBlend<AmbientScene>.Spread? = nil,
        appearance: AmbientAppearance, phase: TimeInterval, look: AmbientBeatLook, grain: CGImage?,
        displayScale: CGFloat
    ) {
        self.contributions = contributions
        self.spread = spread
        self.appearance = appearance
        self.phase = phase
        self.look = look
        self.grain = grain
        self.displayScale = displayScale
    }

    /// The field over a page while it turns: a square of the page's longer side, which covers the page on either side.
    /// Its colors lie where they do in a page of `shape`, so the field can go from the one side to the other without a
    /// jump. It is drawn together with the views around it: a canvas that draws asynchronously is empty for its first
    /// frames. And it is drawn at a quarter of the size and enlarged, which its soft colors don't show: a canvas is
    /// only drawn as far as 128 of its own points past the page, and a page that turns shows more of it than that.
    func coveringTurn(shape: CGSize, side: CGFloat) -> some View {
        let reduction = Self.turnReduction
        var field = self
        field.turningShape = shape
        return field.frame(width: side / reduction, height: side / reduction)
            .scaleEffect(reduction, anchor: .topLeading)
            .frame(width: side, height: side, alignment: .topLeading)
    }

    var body: some View {
        if turningShape != nil {
            canvas(reduction: Self.turnReduction)
        } else if Self.pageReduction > 1 {
            ReducedLayout(reduction: Self.pageReduction) {
                canvas(reduction: Self.pageReduction)
                    .scaleEffect(Self.pageReduction, anchor: .topLeading)
            }
        } else {
            canvas(reduction: 1)
        }
    }

    /// The canvas, which stands for a page `reduction` times its size.
    private func canvas(reduction: CGFloat) -> some View {
        // The asynchronous canvas reads immutable snapshots, never view state.
        let contributions = self.contributions
        let spread = self.spread
        let appearance = self.appearance
        let phase = self.phase
        let look = self.look
        let brightness = look.brightness
        let grain = self.grain
        let displayScale = self.displayScale
        let turningShape = self.turningShape
        let grainScale = turningShape == nil ? reduction : 1
        // Extended range is used for its depth, not for brighter-than-white colors: the canvas keeps more than
        // 8 bits per color and the system dithers it down for the screen. In plain linear mode each fill was rounded
        // to 8 bits as it was drawn, so the field's slow gradients showed as bands, and the grain, drawn last,
        // could only sit on top of them.
        return Canvas(opaque: true, colorMode: Self.colorMode, rendersAsynchronously: turningShape == nil) {
            @Sendable context, canvas in
            var size = canvas
            if reduction > 1 {
                context.scaleBy(x: 1 / reduction, y: 1 / reduction)
                size = CGSize(width: canvas.width * reduction, height: canvas.height * reduction)
            }
            let shape = turningShape ?? size
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .color(.black))
            if let spread {
                // What was there, whole, and over it the new field inside a soft-edged oval grown out of the card.
                AmbientDrawing.draw(spread.base, in: &context, size: size, shape: shape, phase: phase, look: look)
                context.drawLayer { layer in
                    AmbientDrawing.draw(
                        spread.incoming, in: &layer, size: size, shape: shape, phase: phase, look: look)
                    AmbientDrawing.keepSpread(from: spread.origin, grown: spread.fraction, in: &layer, size: size)
                }
            } else {
                AmbientDrawing.draw(contributions, in: &context, size: size, shape: shape, phase: phase, look: look)
            }
            if brightness > 1.0005 { AmbientDrawing.brighten(by: brightness, in: &context, size: size) }
            // Contrast follows the current text color, including during a cover cross-fade and a beat's lift.
            AmbientDrawing.drawLegibility(
                appearance, contributions: contributions, brightness: brightness, in: &context, size: size, shape: shape
            )
            if let grain {
                context.opacity = 0.012
                context.blendMode = .softLight
                context.fill(
                    Path(bounds),
                    with: .tiledImage(
                        Image(decorative: grain, scale: 1), scale: grainScale / max(1, displayScale)
                    ))
            }
        }
    }
}

/// Gives what is inside the page's room divided by `reduction`, for a view that is enlarged by as much. Rounded up to
/// whole points: a canvas ending in half a pixel would leave a line at the page's edge.
private struct ReducedLayout: Layout {
    let reduction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let room = ProposedViewSize(
            width: (bounds.width / reduction).rounded(.up), height: (bounds.height / reduction).rounded(.up))
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: room)
    }
}

enum AmbientDrawing {
    private static let layers = AmbientFieldMotion.layers

    /// Scenes mixed by their weights. The colors fill `size` and lie where they do in a field of `shape`.
    static func draw(
        _ contributions: [AmbientContribution], in context: inout GraphicsContext, size: CGSize, shape: CGSize,
        phase: TimeInterval, look: AmbientBeatLook
    ) {
        if contributions.count == 1, let contribution = contributions.first {
            draw(contribution.scene, in: &context, size: size, shape: shape, phase: phase, look: look)
            return
        }
        for contribution in contributions where contribution.weight > 0 {
            var layer = context
            layer.opacity = contribution.weight
            layer.blendMode = .plusLighter
            layer.drawLayer { contents in
                contents.opacity = 1
                contents.blendMode = .normal
                draw(contribution.scene, in: &contents, size: size, shape: shape, phase: phase, look: look)
            }
        }
    }

    /// Keeps of what the layer holds only an oval with a soft edge, grown out of `origin`: at first it lies inside
    /// the card it starts from, at the end its solid middle reaches past the farthest corner of the field. It
    /// grows at nearly an even pace, a little quicker at first: with a sharper start the color had covered most
    /// of the page within a tenth of a second, which read as a flash and not as leaving the card.
    static func keepSpread(from origin: CGRect, grown fraction: Double, in layer: inout GraphicsContext, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let center = CGPoint(x: origin.midX, y: origin.midY)
        let corners = [
            CGPoint.zero, CGPoint(x: size.width, y: 0), CGPoint(x: 0, y: size.height),
            CGPoint(x: size.width, y: size.height),
        ]
        let farthest = corners.map { hypot($0.x - center.x, $0.y - center.y) }.max() ?? max(size.width, size.height)
        let eased = 1 - pow(1 - min(1, max(0, fraction)), 1.5)
        // The edge is soft over the oval's outer 30%.
        let end = farthest / 0.7 * 1.04
        let width = max(1, origin.width / 2 + (end - origin.width / 2) * eased)
        let height = max(1, origin.height / 2 + (end - origin.height / 2) * eased)
        var mask = layer
        mask.blendMode = .destinationIn
        mask.translateBy(x: center.x, y: center.y)
        // Stretched sideways only, with the gradient's radius in points: drawn a point across and scaled up, the
        // gradient lost its shape and dimmed the whole layer evenly.
        let stretch = width / height
        mask.scaleBy(x: stretch, y: 1)
        // The whole field in the oval's own space, so everything outside the oval is cleared too.
        let field = CGRect(
            x: -center.x / stretch, y: -center.y, width: size.width / stretch, height: size.height
        ).insetBy(dx: -2, dy: -2)
        mask.fill(
            Path(field),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.7),
                    .init(color: .clear, location: 1),
                ]), center: .zero, startRadius: 0, endRadius: height
            ))
    }

    /// - Parameter look: What the beat does to this frame.
    static func draw(
        _ scene: AmbientScene, in context: inout GraphicsContext, size: CGSize, shape: CGSize? = nil,
        phase: TimeInterval, look: AmbientBeatLook = .still
    ) {
        guard size.width > 0, size.height > 0 else { return }
        let shape = shape ?? size
        var field = context
        // A color matrix is linear, so filtering each fill as it is drawn is the same as filtering the finished
        // field, without another full-screen layer.
        if abs(look.saturation - 1) > 0.002 { field.addFilter(.saturation(look.saturation)) }
        drawFallback(scene.appearance, in: &field, size: size, shape: shape, phase: phase, look: look)
        if let texture = scene.texture {
            draw(texture, in: &field, size: size, shape: shape, phase: phase, look: look)
        }
        if look.tint > 0.002, let bold = scene.texture?.boldColor ?? scene.appearance.fallbackColors.first {
            // The color blend takes the bold color's hue and saturation and keeps the field's own light, so a hit
            // changes the colors without a flash of brightness.
            var tint = context
            tint.blendMode = .color
            tint.opacity = min(1, look.tint)
            tint.fill(Path(CGRect(origin: .zero, size: size)), with: .color(bold.color))
        }
    }

    /// Color dodge by a uniform gray divides every channel by the same amount: brighter, with hue and
    /// saturation kept, and no extra layer.
    static func brighten(by brightness: Double, in context: inout GraphicsContext, size: CGSize) {
        var lift = context
        lift.blendMode = .colorDodge
        lift.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .color(Color(.sRGBLinear, white: 1 - 1 / brightness))
        )
    }

    static func drawLegibility(
        _ appearance: AmbientAppearance, contributions: [AmbientContribution], brightness: Double,
        in context: inout GraphicsContext, size: CGSize, shape: CGSize? = nil
    ) {
        let bounds = CGRect(origin: .zero, size: size)
        let shape = shape ?? size
        context.fill(Path(bounds), with: .color(appearance.shade.opacity(appearance.dimming)))
        let opacity = scrimOpacity(contributions, appearance: appearance, brightness: brightness)
        drawScrim(
            in: &context, bounds: bounds, shape: shape, region: appearance.legibilityRegion, shade: appearance.shade,
            opacity: opacity)
        if appearance.legibilityRegion.minX > 0 {
            drawScrim(
                in: &context, bounds: bounds, shape: shape,
                region: CGRect(x: 0, y: 0.62, width: max(0, appearance.legibilityRegion.minX - 0.04), height: 0.38),
                shade: appearance.shade, opacity: opacity
            )
        }
    }

    private static func draw(
        _ texture: AmbientTexture, in context: inout GraphicsContext, size: CGSize, shape: CGSize, phase: TimeInterval,
        look: AmbientBeatLook
    ) {
        var composition = context
        composition.opacity = max(0.2, texture.colorStrength)
        composition.drawLayer { contents in
            contents.opacity = 1
            for (index, patch) in texture.patches.enumerated() {
                let layer = layers[index % layers.count]
                // The base crop grows half as much, so a hit swells the clouds rather than zooming the frame. At its
                // turn to lead only its hits grow more: it covers every corner and never changes size for long.
                let side =
                    index == 0
                    ? AmbientFieldMotion.baseSide(size: shape)
                        * (1 + look.grow / 2 * (1 + max(0, look.emphasis(of: 0))))
                    : max(size.width, size.height) * layer.scale * look.scale(of: index)
                let rect = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
                let center = AmbientFieldMotion.position(of: layer, size: shape, phase: phase)
                var copy = contents
                copy.translateBy(x: center.x, y: center.y)
                copy.rotate(
                    by: .radians(phase * 2 * .pi / layer.period + layer.angle + AmbientFieldMotion.rotation(at: phase)))
                let image = Image(decorative: patch, scale: 1)
                if index == 0 {
                    // The base crop covers every corner throughout its orbit and rotation.
                    copy.draw(image, in: rect)
                } else {
                    copy.drawLayer { cloud in
                        cloud.draw(image, in: rect)
                        cloud.blendMode = .destinationIn
                        // Apply clear alpha across the image edges, beyond the mask path's antialiasing.
                        cloud.fill(
                            Path(rect.insetBy(dx: -side, dy: -side)),
                            with: .radialGradient(
                                Gradient(stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black, location: 0.28),
                                    .init(color: .black.opacity(0.78), location: 0.5),
                                    .init(color: .black.opacity(0.3), location: 0.76),
                                    .init(color: .clear, location: 1),
                                ]), center: .zero, startRadius: 0, endRadius: side / 2
                            ))
                    }
                }
            }
            // A flat cover's own lighter and darker tones drift over it, so the field is seen to move.
            let bounds = CGRect(origin: .zero, size: size)
            for (offset, tone) in texture.tones.enumerated() {
                let layer = layers[(layers.count - 1 - offset) % layers.count]
                let center = AmbientFieldMotion.position(of: layer, size: shape, phase: phase)
                contents.fill(
                    Path(bounds),
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: tone.color.opacity(0.85), location: 0),
                            .init(color: tone.color.opacity(0.45), location: 0.45),
                            .init(color: .clear, location: 1),
                        ]), center: center, startRadius: 0,
                        endRadius: max(size.width, size.height) * 0.6 * look.scale(of: offset + 1)
                    ))
            }
        }
    }

    private static func drawFallback(
        _ appearance: AmbientAppearance, in context: inout GraphicsContext, size: CGSize, shape: CGSize,
        phase: TimeInterval, look: AmbientBeatLook
    ) {
        let bounds = CGRect(origin: .zero, size: size)
        let colors = appearance.fallbackColors
        guard let base = colors.first else { return }
        context.fill(Path(bounds), with: .color(base.color))
        for index in colors.indices.dropFirst() {
            let center = AmbientFieldMotion.position(of: layers[index], size: shape, phase: phase)
            context.fill(
                Path(bounds),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: colors[index].color, location: 0),
                        .init(color: colors[index].color.opacity(0.85), location: 0.3),
                        .init(color: .clear, location: 1),
                    ]), center: center, startRadius: 0,
                    endRadius: max(size.width, size.height) * 0.8 * look.scale(of: index)
                ))
        }
    }

    private static func scrimOpacity(
        _ contributions: [AmbientContribution], appearance: AmbientAppearance, brightness: Double
    ) -> Double {
        var darkest = 0.0
        var brightest = 0.0
        for contribution in contributions {
            let scene = contribution.scene
            let fallback = scene.appearance.fallbackColors.map(\.luminance)
            darkest += min(scene.texture?.darkestLuminance ?? 1, fallback.min() ?? 0) * contribution.weight
            brightest += max(scene.texture?.brightestLuminance ?? 0, fallback.max() ?? 1) * contribution.weight
        }
        // A beat's lift brightens the field before the shade; the scrim deepens with it to hold contrast.
        darkest = min(1, darkest * brightness)
        brightest = min(1, brightest * brightness)
        // Linear compositing keeps every moving crop and cross-fade within these bounds.
        // 4.8:1 leaves headroom for the fine grain while keeping lyric contrast above 4.5:1.
        let shade = appearance.shadeColor.luminance
        darkest = darkest * (1 - appearance.dimming) + shade * appearance.dimming
        brightest = brightest * (1 - appearance.dimming) + shade * appearance.dimming
        if appearance.isDark {
            let ceiling = max(0, (appearance.foregroundLuminance + 0.05) / 4.8 - 0.05)
            return min(1, max(0, (brightest - ceiling) / max(0.0001, brightest - shade)))
        }
        let floor = min(1, 4.8 * (appearance.foregroundLuminance + 0.05) - 0.05)
        return min(1, max(0, (floor - darkest) / max(0.0001, shade - darkest)))
    }

    private static func drawScrim(
        in context: inout GraphicsContext, bounds: CGRect, shape: CGSize, region: CGRect, shade: Color, opacity: Double
    ) {
        guard opacity > 0 else { return }
        context.drawLayer { layer in
            layer.fill(
                Path(bounds),
                with: .linearGradient(
                    featheredGradient(start: region.minY, end: region.maxY, color: shade.opacity(opacity)),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: shape.height)
                ))
            layer.blendMode = .destinationIn
            layer.fill(
                Path(bounds),
                with: .linearGradient(
                    featheredGradient(start: region.minX, end: region.maxX, color: .black),
                    startPoint: .zero, endPoint: CGPoint(x: shape.width, y: 0)
                ))
        }
    }

    private static func featheredGradient(start: CGFloat, end: CGFloat, color: Color) -> Gradient {
        var stops: [Gradient.Stop] = []
        if start > 0 {
            stops.append(.init(color: .clear, location: 0))
            stops.append(.init(color: .clear, location: max(0, start - 0.14)))
            stops.append(.init(color: color, location: start))
        } else {
            stops.append(.init(color: color, location: 0))
        }
        if end < 1 {
            stops.append(.init(color: color, location: end))
            stops.append(.init(color: .clear, location: min(1, end + 0.14)))
            stops.append(.init(color: .clear, location: 1))
        } else {
            stops.append(.init(color: color, location: 1))
        }
        return Gradient(stops: stops)
    }
}

extension AmbientColorTreatment.RGB {
    fileprivate var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
}
