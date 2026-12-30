import CoreGraphics
import DesignSystem
import Foundation
import Observation
import SwiftUI

/// The part of a cover's field that lies behind `frame`, as it will look behind Now Playing once the cover's song
/// plays: the same colors in the same places, moving the same way. It is the background of the next-song card, so
/// the card is a window onto the coming song's own backdrop.
@MainActor
public struct AmbientWindow: View {
    let artworkURL: URL?
    let palette: ArtworkPalette
    let frame: CGRect
    let place: AmbientPlace

    @Environment(\.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var texture: AmbientTexture?
    @State private var loadedSource: AmbientArtworkSource?

    /// - Parameter frame: The window on screen, in global points.
    public init(artworkURL: URL?, palette: ArtworkPalette, frame: CGRect, place: AmbientPlace = .shared) {
        self.artworkURL = artworkURL
        self.palette = palette
        self.frame = frame
        self.place = place
    }

    public var body: some View {
        let field = place.fieldFrame
        let source = AmbientArtworkSource(
            url: artworkURL, revision: ArtworkPipeline.shared.decodedImageRevision(for: artworkURL)
        )
        let appearance = AmbientBackground.appearance(
            for: palette, in: environment, dimming: place.dimming, legibilityRegion: place.legibilityRegion
        )
        let answersBeat = place.fieldAnswersBeat
        let scene = AmbientScene(
            texture: loadedSource == source ? texture : AmbientMemo.newest(for: source)?.texture ?? texture,
            appearance: appearance
        )
        let offset = CGSize(width: field.minX - frame.minX, height: field.minY - frame.minY)
        let size = field.size
        // At the field's own rate: at twelve pictures a second the piece moved in steps beside the page's field
        // (on a phone, the card's own gradient stuttered).
        TimelineView(
            .animation(
                minimumInterval: 1 / AmbientFieldMotion.framesPerSecond,
                paused: scenePhase != .active || !place.fieldIsMoving)
        ) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let phase = (AmbientMemo.motion?.phase(at: now) ?? 6) + AmbientMemo.beat.phaseOffset
            // Without the beat the page's leading cloud was larger and stronger than the card's, and slid past
            // behind it.
            let look = answersBeat ? AmbientMemo.beat.look(colors: AmbientBeatColors.current) : .still
            // As small as the field behind it, and enlarged.
            let reduction = AmbientRenderer.pageReduction
            ReducedLayout(reduction: reduction) {
                Canvas(opaque: false, colorMode: .extendedLinear, rendersAsynchronously: true) {
                    @Sendable context, _ in
                    guard size.width > 0, size.height > 0 else { return }
                    context.scaleBy(x: 1 / reduction, y: 1 / reduction)
                    context.translateBy(x: offset.width, y: offset.height)
                    AmbientDrawing.draw(scene, in: &context, size: size, phase: phase, look: look)
                    if look.brightness > 1.0005 {
                        AmbientDrawing.brighten(by: look.brightness, in: &context, size: size)
                    }
                    AmbientDrawing.drawLegibility(
                        appearance, contributions: [AmbientContribution(scene: scene, weight: 1)],
                        brightness: look.brightness, in: &context, size: size
                    )
                }
                .scaleEffect(reduction, anchor: .topLeading)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: source) { await load(source) }
    }

    /// Whether a window onto this cover's field can be shown at once.
    public static func isPrepared(artworkURL: URL?) -> Bool {
        AmbientMemo.newest(
            for: AmbientArtworkSource(
                url: artworkURL, revision: ArtworkPipeline.shared.decodedImageRevision(for: artworkURL))) != nil
    }

    /// Makes a cover's field ahead of showing a window onto it, so the window appears whole instead of going
    /// from plain colors to the finished field in front of the listener. False when the cover can't be read.
    public static func prepare(artworkURL: URL?) async -> Bool {
        let source = AmbientArtworkSource(
            url: artworkURL, revision: ArtworkPipeline.shared.decodedImageRevision(for: artworkURL)
        )
        if AmbientMemo.texture(for: source) != nil { return true }
        guard let artworkURL,
            let image = try? await ArtworkPipeline.shared.decodedImage(for: artworkURL, pixelSize: 128),
            let prepared = try? await AmbientTextureProcessor.shared.prepare(image)
        else { return false }
        AmbientMemo.store(prepared, for: source)
        return true
    }

    /// Makes the cover's texture and leaves it where the field behind Now Playing finds it, so the song's own
    /// backdrop needs no wait when it starts.
    private func load(_ source: AmbientArtworkSource) async {
        if let ready = AmbientMemo.texture(for: source) {
            texture = ready
            loadedSource = source
            return
        }
        guard let url = source.url else { return }
        do {
            let image = try await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: 128)
            let prepared = try await AmbientTextureProcessor.shared.prepare(image)
            try Task.checkCancellation()
            texture = prepared
            loadedSource = source
            AmbientMemo.store(prepared, for: source)
            #if DEBUG
            if AmbientSpreadTrace.isOn {
                AmbientSpreadTrace.log("SPREADTRACE card made its field for \(url.lastPathComponent)")
            }
            #endif
        } catch {
            #if DEBUG
            if AmbientSpreadTrace.isOn {
                AmbientSpreadTrace.log("SPREADTRACE card has no field for \(url.lastPathComponent): \(error)")
            }
            #endif
        }
    }
}

/// A cover's whole field, standing still and as large as the view it lies behind: the background of a small card
/// that stands for one song. Clear until the cover has been read.
@MainActor
public struct AmbientCard: View {
    let artworkURL: URL?
    let palette: ArtworkPalette

    @Environment(\.self) private var environment
    @State private var texture: AmbientTexture?

    public init(artworkURL: URL?, palette: ArtworkPalette) {
        self.artworkURL = artworkURL
        self.palette = palette
    }

    public var body: some View {
        let source = AmbientArtworkSource(
            url: artworkURL, revision: ArtworkPipeline.shared.decodedImageRevision(for: artworkURL)
        )
        let appearance = AmbientBackground.appearance(
            for: palette, in: environment, dimming: 0.10, legibilityRegion: CGRect(x: 0, y: 0, width: 1, height: 1)
        )
        let ready = texture ?? AmbientMemo.texture(for: source)
        let scene = AmbientScene(texture: ready, appearance: appearance)
        Canvas(opaque: false, colorMode: .extendedLinear) { @Sendable context, size in
            guard size.width > 0, size.height > 0 else { return }
            AmbientDrawing.draw(scene, in: &context, size: size, phase: 6)
            AmbientDrawing.drawLegibility(
                appearance, contributions: [AmbientContribution(scene: scene, weight: 1)], brightness: 1,
                in: &context, size: size
            )
        }
        .opacity(ready == nil ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: ready == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            guard ready == nil, let artworkURL,
                let image = try? await ArtworkPipeline.shared.decodedImage(for: artworkURL, pixelSize: 128)
            else { return }
            // Kept here only: the shared memory holds the few covers the player is about to show.
            texture = try? await AmbientTextureProcessor.shared.prepare(image)
        }
    }
}
