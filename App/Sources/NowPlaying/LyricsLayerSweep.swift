import CoreImage
import LyricsKit
import PlaybackEngine
import QuartzCore
import SwiftUI
import UIKit

/// Where a hosted lyric line hands its word sweep to Core Animation. SwiftUI redrawing the sweep every frame
/// kept about half the main thread busy on a real song, mostly rebuilding display lists, and froze the app on long
/// word-timed lines. The line now draws two still looks once (every word unsung, every word sung) and the layer
/// renderer moves slices of them per frame: each word's or letter's lift, the feathered edge and the held-letter glow.
@MainActor
final class LyricsLayerSweepSink {
    /// The hosted row's coordinate space, which the layer renderer's part view shares.
    static let space = "lyricsLayerPart"

    var model: LyricsLayerSweepModel? {
        didSet { revision += 1 }
    }
    private(set) var revision = 0
    /// The line's size, which the part view springs on Core Animation instead of SwiftUI animating `scaleEffect`
    /// every frame (its 0.89 s spring caused line changes' longest main-thread turns).
    var scale: LyricsLayerScale?
}

struct LyricsLayerScale: Equatable {
    let value: CGFloat
    /// The text's leading or trailing edge, vertically centered, in the hosted row.
    let anchor: CGPoint
    let animates: Bool
}

struct LyricsLayerSweepModel {
    struct Run {
        /// The run's typographic rect in text coordinates, its wrapped line's alignment included.
        let rect: CGRect
        /// Its wrapped line, top to bottom, in text coordinates.
        let lineSpan: ClosedRange<CGFloat>
        /// The width of the runs before it, which the bright edge is measured along.
        let advance: CGFloat
        let timing: LyricsWordTiming?
        /// Source word for this slice; resolved once when text is laid out.
        let segment: LyricsSweepSegment?
        /// Its wrapped line, from the top; the pose images draw each line `lineSeparation` further down.
        var lineIndex = 0
    }

    let runs: [Run]
    /// Where text coordinates start in the hosted row.
    let textOrigin: CGPoint
    /// The pose images' frame in the hosted row.
    let canvasFrame: CGRect
    let segments: [LyricsSweepSegment]
    let width: Double
    let fontSize: CGFloat
    let edge: CGFloat
    let smoothing: TimeInterval
    let timings: [LyricsWordTiming]
    let isActive: Bool
    let clockSource: LyricsClockSource
    /// Changes whenever the poses would draw differently (layout, color, size).
    let poseKey: Int
    /// Extra space between wrapped lines in the pose images only; slices are placed at the real lines.
    var lineSeparation: CGFloat = 0
    /// Draws the line once with every word unsung (`false`) or sung (`true`), with no lift or glow.
    let renderPose: @MainActor (_ sung: Bool) -> CGImage?
}

/// The Core Animation side of one hosted row's sweep.
@MainActor
final class LyricsLayerSweep {
    let layer = CALayer()
    /// How much of the line the sweep draws (0...1); the hosted row draws the rest.
    private(set) var visibility: Float = 0

    private struct RunLayers {
        let dim = CALayer()
        let lit = CALayer()
        let mask = CAGradientLayer()
        let glow = CALayer()
        /// Where the run sits at rest, in the hosted row.
        var slice = CGRect.zero
    }

    private var model: LyricsLayerSweepModel?
    private var revision = -1
    private var poseKey: Int?
    private var poses: (dim: CGImage, lit: CGImage, scale: CGFloat)?
    private var runLayers: [RunLayers] = []
    private var glowTask: Task<Void, Never>?
    private var motion = LyricsMotionState()
    private var motionWasPreviewing = false
    private var fade = (from: Float(0), to: Float(0), start: CFTimeInterval(0), duration: CFTimeInterval(0))

    /// White to clear along a smoothstep, as `LyricsWordRenderer.feather` draws it.
    private static let featherColors: [CGColor] = (0...6).map { step in
        let x = Double(step) / 6
        return UIColor.white.withAlphaComponent(1 - x * x * (3 - 2 * x)).cgColor
    }
    private static let featherLocations: [NSNumber] = (0...6).map { NSNumber(value: Double($0) / 6) }
    /// The held-letter glow: `LyricsWordRenderer` casts a white shadow of radius 4 + 6 × glow.
    private nonisolated static let glowRoom: CGFloat = 12
    private nonisolated static let glowSigma: CGFloat = 4

    init() {
        layer.anchorPoint = .zero
        layer.isHidden = true
    }

    /// Follows the sink's latest line and moves the sweep for this frame. Returns whether it drew the line's poses,
    /// which costs a few milliseconds of main thread and counts as the frame's one snapshot.
    @discardableResult
    func update(
        sink: LyricsLayerSweepSink, time: CFTimeInterval, maySnapshot: Bool, displayScale: CGFloat,
        isVisible: Bool = true
    ) -> Bool {
        if sink.revision != revision {
            revision = sink.revision
            adopt(sink.model, time: time)
        }
        visibility = currentVisibility(at: time)
        guard let model, visibility > 0 || fade.to > 0 else {
            tearDown()
            return false
        }
        guard isVisible else {
            layer.isHidden = true
            return false
        }
        var drewPoses = false
        if poses == nil {
            #if DEBUG
            let started = CACurrentMediaTime()
            #endif
            guard maySnapshot, let dim = model.renderPose(false), let lit = model.renderPose(true) else {
                visibility = 0
                layer.isHidden = true
                return false
            }
            poses = (dim, lit, displayScale)
            buildLayers(model, dim: dim, lit: lit, scale: displayScale)
            #if DEBUG
            LyricsCostTrace.log("POSES", since: started)
            #endif
            drewPoses = true
        }
        layer.isHidden = false
        layer.opacity = visibility
        move(model, time: time)
        return drewPoses
    }

    private func adopt(_ newModel: LyricsLayerSweepModel?, time: CFTimeInterval) {
        let wasActive = model?.isActive ?? false
        model = newModel
        guard let newModel else {
            fade = (0, 0, time, 0)
            tearDown()
            return
        }
        if newModel.poseKey != poseKey {
            poseKey = newModel.poseKey
            tearDown()
        }
        if newModel.isActive != wasActive {
            let from = currentVisibility(at: time)
            let to: Float = newModel.isActive ? 1 : 0
            fade = (from, to, time, newModel.isActive ? LyricsStyle.softFadeIn : LyricsStyle.softFadeOut)
            if newModel.isActive { motion.reset() }
        }
    }

    private func currentVisibility(at time: CFTimeInterval) -> Float {
        guard fade.duration > 0 else { return fade.to }
        let t = Float(min(1, max(0, (time - fade.start) / fade.duration)))
        // SwiftUI's easeInOut.
        let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        return fade.from + (fade.to - fade.from) * eased
    }

    private func tearDown() {
        glowTask?.cancel()
        glowTask = nil
        guard poses != nil || !runLayers.isEmpty else { return }
        poses = nil
        runLayers = []
        layer.sublayers = nil
        layer.isHidden = true
    }

    private func buildLayers(_ model: LyricsLayerSweepModel, dim: CGImage, lit: CGImage, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayers = nil
        let lines = (model.runs.map(\.lineIndex).max() ?? 0) + 1
        // The pose images: the row's canvas, taller by the space added between wrapped lines.
        var canvas = model.canvasFrame
        canvas.size.height += CGFloat(lines - 1) * model.lineSeparation
        var built: [RunLayers] = []
        var glowSlices: [CGRect] = []
        for run in model.runs {
            var layers = RunLayers()
            let slice = Self.slice(run, model: model)
            layers.slice = slice
            // Where the slice's line was drawn in the poses.
            let source = slice.offsetBy(dx: 0, dy: CGFloat(run.lineIndex) * model.lineSeparation)
            let unit = CGRect(
                x: (source.minX - canvas.minX) / canvas.width, y: (source.minY - canvas.minY) / canvas.height,
                width: source.width / canvas.width, height: source.height / canvas.height
            )
            for (sliceLayer, image) in [(layers.dim, dim), (layers.lit, lit)] {
                sliceLayer.contents = image
                sliceLayer.contentsRect = unit
                sliceLayer.contentsScale = scale
                sliceLayer.anchorPoint = .zero
                sliceLayer.frame = slice
            }
            layers.mask.colors = Self.featherColors
            layers.mask.locations = Self.featherLocations
            layers.mask.frame = CGRect(origin: .zero, size: slice.size)
            layers.lit.mask = layers.mask
            layers.glow.anchorPoint = .zero
            layers.glow.frame = slice.insetBy(dx: -Self.glowRoom, dy: -Self.glowRoom)
            layers.glow.opacity = 0
            built.append(layers)
            // In pose pixels.
            glowSlices.append(
                CGRect(
                    x: (source.minX - canvas.minX) * scale, y: (source.minY - canvas.minY) * scale,
                    width: source.width * scale, height: source.height * scale
                ))
        }
        // Same order as the Canvas: the dim pass, the glow, then the lit pass.
        built.forEach { layer.addSublayer($0.dim) }
        built.forEach { layer.addSublayer($0.glow) }
        built.forEach { layer.addSublayer($0.lit) }
        CATransaction.commit()
        runLayers = built

        // Only held letters glow; their blurred copies are made once, off the main thread.
        let glowing = model.runs.indices.filter { model.runs[$0].timing?.letterIndex != nil }
        guard !glowing.isEmpty else { return }
        let key = poseKey
        glowTask = Task.detached(priority: .userInitiated) { [glowSlices] in
            let images = glowing.map { index in
                (index, Self.glowImage(from: lit, slice: glowSlices[index], scale: scale))
            }
            await MainActor.run { [weak self] in
                guard let self, self.poseKey == key, !Task.isCancelled else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for (index, image) in images where self.runLayers.indices.contains(index) {
                    self.runLayers[index].glow.contents = image
                    self.runLayers[index].glow.contentsScale = scale
                }
                CATransaction.commit()
            }
        }
    }

    /// The run's slice of the poses, in the hosted row: its own width and its wrapped line's height, with headroom
    /// for accents above and descenders below.
    private static func slice(_ run: LyricsLayerSweepModel.Run, model: LyricsLayerSweepModel) -> CGRect {
        // With the lines spread apart in the poses, each slice can reach well past its line box: accents and the
        // lift above, letter tails (g, y, p) below.
        let room = model.lineSeparation > 0 ? model.fontSize * 0.45 : model.fontSize * 0.1
        let top = run.lineSpan.lowerBound - max(room, model.fontSize * 0.15)
        let bottom = run.lineSpan.upperBound + max(room, model.fontSize * 0.05)
        return CGRect(
            x: model.textOrigin.x + run.rect.minX, y: model.textOrigin.y + top,
            width: run.rect.width, height: bottom - top
        ).intersection(model.canvasFrame)
    }

    /// The run's own letters blurred into clear space around them, so neighbors and other lines never glow.
    private nonisolated static func glowImage(from lit: CGImage, slice: CGRect, scale: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: lit)
        // Core Image's origin is the bottom left.
        let flipped = CGRect(
            x: slice.minX, y: CGFloat(lit.height) - slice.maxY, width: slice.width, height: slice.height)
        let letters = input.cropped(to: flipped.intersection(input.extent))
        let blurred = letters.applyingGaussianBlur(sigma: glowSigma * scale)
        let room = glowRoom * scale
        return LyricsLayerSweepContext.shared.createCGImage(blurred, from: flipped.insetBy(dx: -room, dy: -room))
    }

    /// One display frame: the springs, the bright edge, then every run's lift, mask and glow.
    private func move(_ model: LyricsLayerSweepModel, time: CFTimeInterval) {
        let frame = model.clockSource.frame
        let position = frame.clock.position(at: LyricsFrameTime.hostTime)
        let targets = model.timings.map { $0.target(at: position) }
        if frame.scrub.isPreviewing || motionWasPreviewing {
            motionWasPreviewing = frame.scrub.isPreviewing
            motion.reset()
            motion.advance(toward: targets, at: time - 10)
        }
        motion.advance(toward: targets, at: time)
        let values = motion.values
        // One edge for the whole line, shared by every timed run, so the sweep keeps one motion across words.
        let lineMask =
            model.segments.isEmpty || LyricsSoftMotion.usesWordEdges
            ? nil
            : LyricsSoftMotion.lineMask(
                at: position, segments: model.segments, lineWidth: model.width, edgeWidth: Double(model.edge),
                smoothing: model.smoothing
            )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (run, layers) in zip(model.runs, runLayers) {
            var lift: CGFloat = 0
            var glow: Float = 0
            if let timing = run.timing {
                let isLetter = timing.letterIndex != nil
                let value = values.indices.contains(timing.motionIndex) ? values[timing.motionIndex] : .unsung
                let height =
                    isLetter
                    ? value.height
                    : LyricsSoftMotion.wordHeight(start: timing.start, end: timing.end, at: position)
                lift = height * model.fontSize
                if isLetter { glow = Float(value.glow) }
            }
            let mask =
                LyricsSoftMotion.usesWordEdges
                ? run.segment.map {
                    LyricsSoftMotion.sourceMask(
                        at: position, segment: $0, edgeWidth: Double(model.edge), smoothing: model.smoothing)
                }
                : run.segment == nil ? nil : lineMask
            let lit = run.rect.minX + CGFloat(mask?.lowerBound ?? -Double(model.edge)) - run.advance
            let reach = CGFloat(mask.map { $0.upperBound - $0.lowerBound } ?? Double(model.edge))
            let fullyLit = lit >= run.rect.maxX
            let unlit = lit + reach <= run.rect.minX
            let origin = CGPoint(x: layers.slice.minX, y: layers.slice.minY + lift)
            layers.dim.isHidden = fullyLit
            layers.lit.isHidden = unlit
            layers.dim.position = origin
            layers.lit.position = origin
            if !unlit {
                // The line's one softened edge, seen through this run.
                let start = (lit - run.rect.minX) / max(1, run.rect.width)
                let end = (lit + max(reach, 0.5) - run.rect.minX) / max(1, run.rect.width)
                layers.mask.startPoint = CGPoint(x: start, y: 0.5)
                layers.mask.endPoint = CGPoint(x: end, y: 0.5)
            }
            layers.glow.opacity = glow
            if glow > 0 {
                layers.glow.position = CGPoint(x: origin.x - Self.glowRoom, y: origin.y - Self.glowRoom)
            }
        }
        CATransaction.commit()
    }
}

/// Core Image is documented as safe to use from any thread.
enum LyricsLayerSweepContext {
    nonisolated(unsafe) static let shared = CIContext(options: [.cacheIntermediates: false])
}

#if DEBUG
/// With `-SongbirdDebugHitches`, logs lyric work on the main thread that took 4 ms or more.
enum LyricsCostTrace {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugHitches")

    static func log(_ label: String, since started: CFTimeInterval) {
        guard isOn else { return }
        let milliseconds = (CACurrentMediaTime() - started) * 1_000
        if milliseconds >= 4 { print(String(format: "COST %@ %.1f ms", label, milliseconds)) }
    }
}
#endif
