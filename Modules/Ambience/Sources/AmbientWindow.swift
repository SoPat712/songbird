import CoreGraphics
import DesignSystem
import Foundation
import Observation
import SwiftUI

/// Where the field behind Now Playing is, and the card in front of it that stands for the coming song. The card
/// shows its song's field through itself (`AmbientWindow`), and when that song starts the field grows out of the
/// card.
@MainActor
@Observable
public final class AmbientPlace {
    public static let shared = AmbientPlace()

    public struct Card: Equatable, Sendable {
        /// Whose card it is (the queue entry), so a card that goes away clears only its own word.
        public var id: UUID
        public var artworkURL: URL?
        /// On screen, in global points.
        public var frame: CGRect

        public init(id: UUID, artworkURL: URL?, frame: CGRect) {
            self.id = id
            self.artworkURL = artworkURL
            self.frame = frame
        }
    }

    /// The card for the coming song, while one is on screen. It isn't observed: the card reports its frame on every frame
    /// it moves, and each of those used to redraw the whole field behind Now Playing.
    @ObservationIgnored public var card: Card? {
        didSet {
            guard let oldValue, oldValue.id != card?.id else { return }
            lastCard = (oldValue, ProcessInfo.processInfo.systemUptime)
        }
    }
    @ObservationIgnored private var lastCard: (card: Card, leftAt: TimeInterval)?
    /// The song the listener has just gone back from, whose field returns to its card.
    @ObservationIgnored var returningSong: UUID?

    /// The card that stands for this song, or stood for it until a moment ago: when the song starts, the card has often
    /// turned to the one after it already.
    func card(for song: UUID) -> Card? {
        if let card, card.id == song { return card }
        guard let lastCard, lastCard.card.id == song, ProcessInfo.processInfo.systemUptime - lastCard.leftAt < 1 else {
            return nil
        }
        return lastCard.card
    }

    /// The card in front, or the last one there was: behind the queue's last song there is none, and the one that comes
    /// when the listener goes back from it stands where that one stood.
    var newestCard: Card? { card ?? lastCard?.card }

    /// Whether the listener has just gone back from this song, so that its field is on its way into its card.
    public func isReturning(_ song: UUID) -> Bool { returningSong == song }

    /// The card's frame this instant, from the list that scrolls it: the frame in `card` is from when it was last
    /// laid out.
    @ObservationIgnored public var cardFrameNow: (@MainActor () -> CGRect?)?
    /// The field on screen, in global points.
    public internal(set) var fieldFrame = CGRect.zero
    /// Whether that field moves right now. The card in front of it stands still with it.
    public internal(set) var fieldIsMoving = false
    /// Whether that field answers the beat, so that the card's clouds grow and shine with the page's.
    public internal(set) var fieldAnswersBeat = false
    /// Whether that field shows its cover's colors, or has begun to fade to them. Before, it is one plain color.
    public internal(set) var fieldHasItsColors = false
    /// How that field is shaded, and where its words are.
    var dimming = 0.10
    var legibilityRegion = CGRect(x: 0, y: 0.14, width: 1, height: 0.86)

    public init() {}
}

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
