import CoreGraphics
import DesignSystem
import Foundation
import OSLog
import SwiftUI

/// The slowly moving, artwork-colored backdrop behind Now Playing.
@MainActor
public struct AmbientBackground: View {
    let artworkURL: URL?
    let palette: ArtworkPalette?
    let crossfadePalette: ArtworkPalette?
    let crossfade: AmbientCrossfade?
    let isPlaying: Bool
    let dimming: Double
    let legibilityRegion: CGRect
    let motionEnabled: Bool
    let levels: (any AmbientLevelSource)?
    /// The page in front shows a card for the coming song, and its field should grow out of that card.
    let place: AmbientPlace?
    let spreadsFromCard: Bool
    private let previewCover: CGImage?
    /// A way of answering the beat with colors for this field alone, for comparing them side by side.
    private let beatColors: AmbientBeatColors?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.self) private var environment
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false
    @State private var savesPower = AmbientEconomy.isNeededNow
    @State private var motion = AmbientMotion()
    @State private var isAdvancing = false
    @State private var isCrossFading = false
    @State private var fadeID = UUID()
    @State private var texture: AmbientTexture?
    @State private var grain: CGImage?
    @State private var loadedSource: AmbientArtworkSource?
    @State private var latestAppearance: AmbientAppearance?
    @State private var blend: AmbientBlend<AmbientScene>?
    @State private var activeCrossfadeID: UUID?
    @State private var stillFrame: AmbientStillFrame?
    /// Where the field is on screen.
    @State private var fieldFrame = CGRect.zero
    /// While the phone turns, the field is drawn once more over itself, as a square of the longer side.
    @State private var turn: Turn?
    /// The card the cover that just arrived stood on, in the field's own points, and when it arrived.
    @State private var spreadFrom: (origin: CGRect, at: TimeInterval)?

    /// - Parameters:
    ///   - artworkURL: The playing song's cover; its colors drive the backdrop.
    ///   - palette: Colors already extracted from the cover, used until (or instead of) the image.
    ///   - crossfadePalette: The prefetched incoming cover colors during an audio overlap.
    ///   - crossfade: Render-clock progress for the actual audio overlap, or nil for a normal cover fade.
    ///   - isPlaying: Motion slows to a stop while paused.
    ///   - dimming: Global shading, capped at 0.15; stronger contrast stays in the text region.
    ///   - legibilityRegion: A unit-coordinate rectangle containing the lyrics, queue or metadata.
    ///     Extra contrast fades in around this region without obscuring the rest of the cover.
    ///   - motionEnabled: Whether to animate; Reduce Motion, Low Power Mode and a device that has
    ///     become too warm also stop motion.
    ///   - levels: The playing audio, which the field swells and quickens with. Nil keeps the usual motion.
    ///   - place: Where this field tells cards in front of it how big it is and where (`AmbientWindow`). Only
    ///     the one field behind Now Playing has one.
    ///   - spreadsFromCard: While true, a cover that arrives having stood on `place`'s card grows out of that
    ///     card instead of fading in everywhere.
    public init(
        artworkURL: URL?, palette: ArtworkPalette?, isPlaying: Bool = true, dimming: Double = 0.08,
        legibilityRegion: CGRect = CGRect(x: 0, y: 0.14, width: 1, height: 0.86),
        motionEnabled: Bool = true, crossfadePalette: ArtworkPalette? = nil, crossfade: AmbientCrossfade? = nil,
        levels: (any AmbientLevelSource)? = nil, place: AmbientPlace? = nil, spreadsFromCard: Bool = false
    ) {
        self.place = place
        self.spreadsFromCard = spreadsFromCard
        self.artworkURL = artworkURL
        self.palette = palette
        self.crossfadePalette = crossfadePalette
        self.crossfade = crossfade
        self.isPlaying = isPlaying
        self.dimming = dimming.isFinite ? min(0.15, max(0, dimming)) : 0.08
        let region = legibilityRegion.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        self.legibilityRegion =
            region.isNull || region.isEmpty
            ? CGRect(x: 0, y: 0.14, width: 1, height: 0.86) : region
        self.motionEnabled = motionEnabled
        self.levels = levels
        previewCover = nil
        beatColors = nil
        // A second backdrop for the same cover (a sheet over Now Playing) starts finished and in step.
        let source = AmbientArtworkSource(
            url: artworkURL, revision: ArtworkPipeline.shared.decodedImageRevision(for: artworkURL))
        if let known = AmbientMemo.newest(for: source) {
            _texture = State(initialValue: known.texture)
            _loadedSource = State(initialValue: known.source)
        }
        _grain = State(initialValue: AmbientMemo.grain)
        if let motion = AmbientMemo.motion { _motion = State(initialValue: motion) }
    }

    init(
        previewCover: CGImage, palette: ArtworkPalette, motionEnabled: Bool, levels: (any AmbientLevelSource)? = nil,
        beatColors: AmbientBeatColors? = nil
    ) {
        artworkURL = nil
        self.palette = palette
        crossfadePalette = nil
        crossfade = nil
        isPlaying = true
        dimming = 0.08
        legibilityRegion = CGRect(x: 0, y: 0.14, width: 1, height: 0.86)
        self.motionEnabled = motionEnabled
        self.levels = levels
        place = nil
        spreadsFromCard = false
        self.previewCover = previewCover
        self.beatColors = beatColors
    }

    public var body: some View {
        let colors = palette ?? ArtworkPalette.nowPlayingFallback
        let appearance = self.appearance(for: colors)
        let incomingAppearance = self.appearance(for: crossfadePalette ?? colors)
        let sceneAppearance = crossfade == nil ? appearance : incomingAppearance
        let isActive = isVisible && scenePhase == .active
        let source = AmbientArtworkSource(
            url: artworkURL, revision: ArtworkPipeline.shared.decodedImageRevision(for: artworkURL)
        )
        let loadRequest = AmbientLoadRequest(source: source, isActive: isActive)
        let motionRequest = AmbientMotionRequest(
            allowsMotion: isActive && motionEnabled && !reduceMotion && !savesPower,
            isPlaying: isPlaying
        )
        let respondsToBeat = isActive && canRespondToBeat
        TimelineView(
            .animation(
                minimumInterval: 1 / AmbientFieldMotion.framesPerSecond,
                paused: !isActive || reduceMotion
                    || (turn == nil && !isAdvancing && !isCrossFading && crossfade?.isAdvancing != true)
            )
        ) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let composition = blend ?? AmbientBlend(scene: AmbientScene(texture: texture, appearance: appearance))
            let frame = isActive ? nil : stillFrame
            let beat = beatFrame(at: now, responds: respondsToBeat && frame == nil)
            #if DEBUG
            let _ = AmbientSpreadTrace.drawn(composition.spread(at: now)?.fraction, at: now)
            #endif
            let field = AmbientRenderer(
                contributions: frame?.contributions
                    ?? composition.contributions(
                        at: now, progress: reduceMotion ? 1 : crossfade?.progress(at: now)
                    ),
                spread: frame == nil && !reduceMotion
                    ? composition.spread(at: now, progress: crossfade?.progress(at: now)) : nil,
                appearance: frame?.appearance ?? appearance,
                phase: frame?.phase ?? motion.phase(at: now) + beat.phaseOffset, look: frame?.look ?? beat.look,
                grain: grain, displayScale: displayScale
            )
            // The page turns with the phone, but the field is in its new shape long before the turn is over: half the
            // page showed the plain color under it. The square covers both shapes. It goes over the field, not
            // under it, or the edge between the two showed; and it is there in the pass that lays out the new
            // shape, before `turn` is set. Its colors start where they were and move to their places in the new
            // shape, so nothing jumps when it comes or goes.
            field.overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    if let shape = turningShape(in: proxy.size, at: now) {
                        field.coveringTurn(shape: shape, side: max(proxy.size.width, proxy.size.height))
                            .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    }
                }
            }
        }
        // The field itself, measured inside `ignoresSafeArea`: outside it the frame is the safe area's, and the
        // card's place came out a status bar too high.
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: { frame in
            if hasTurned(to: frame.size) {
                let now = ProcessInfo.processInfo.systemUptime
                turn = Turn(from: turn?.shape(at: now) ?? fieldFrame.size, to: frame.size, began: now)
            }
            fieldFrame = frame
            place?.fieldFrame = frame
        }
        .background(colors.background)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            savesPower = AmbientEconomy.isNeededNow
            if scenePhase == .active { stillFrame = nil }
            isVisible = true
        }
        .onDisappear {
            pause(appearance: appearance)
            isVisible = false
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                savesPower = AmbientEconomy.isNeededNow
                stillFrame = nil
            } else {
                pause(appearance: appearance)
            }
        }
        .onChange(of: AmbientCardWatch(artworkURL: artworkURL, card: spreadsFromCard ? place?.card : nil)) { old, new in
            spreadFromCard(old: old, new: new, appearance: sceneAppearance)
        }
        .onChange(of: crossfade?.id, initial: true) {
            if let crossfade {
                beginCrossfade(
                    crossfade.id,
                    scene: AmbientScene(texture: loadedSource == source ? texture : nil, appearance: sceneAppearance)
                )
            } else if activeCrossfadeID != nil {
                blend?.finish()
                activeCrossfadeID = nil
                isCrossFading = false
                fadeID = UUID()
            }
        }
        .onChange(of: sceneAppearance, initial: true) {
            latestAppearance = sceneAppearance
            present(
                AmbientScene(
                    texture: crossfade == nil || loadedSource == source ? texture : nil, appearance: sceneAppearance
                ))
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)
        ) { _ in
            savesPower = AmbientEconomy.isNeededNow
        }
        .onReceive(
            NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
                .receive(on: RunLoop.main)
        ) { _ in
            savesPower = AmbientEconomy.isNeededNow
        }
        .onChange(of: isAdvancing, initial: true) { place?.fieldIsMoving = isAdvancing }
        .onChange(of: answersBeat, initial: true) { place?.fieldAnswersBeat = answersBeat }
        .onChange(of: artworkURL == nil || loadedSource?.url == artworkURL, initial: true) { _, hasItsColors in
            place?.fieldHasItsColors = hasItsColors
        }
        .onChange(of: AmbientShading(dimming: dimming, region: legibilityRegion), initial: true) { _, shading in
            place?.dimming = shading.dimming
            place?.legibilityRegion = shading.region
        }
        .task(id: loadRequest) {
            await load(loadRequest, appearance: sceneAppearance)
        }
        .task(id: motionRequest) {
            await updateMotion(motionRequest)
        }
        .task(id: turn?.id) {
            guard turn != nil else { return }
            do { try await Task.sleep(for: Turn.duration) } catch { return }
            withAnimation(.easeOut(duration: 0.3)) { turn = nil }
        }
        .task(id: respondsToBeat) {
            guard respondsToBeat, let levels else { return }
            // The audio is measured only while this field can show the response.
            levels.beginAmbientLevels()
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3_600)) }
            levels.endAmbientLevels()
        }
        .task(id: AmbientFadeRequest(id: fadeID, isActive: isActive)) {
            guard isActive, isCrossFading, activeCrossfadeID == nil else { return }
            do {
                let remaining = blend?.remaining(at: ProcessInfo.processInfo.systemUptime) ?? 0
                if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
                try Task.checkCancellation()
                blend?.finish()
                isCrossFading = false
            } catch {
                // A replacement cover or hidden view cancels this fade's cleanup.
            }
        }
    }

    /// The shape the colors lie in while a page of this size turns, or nil for one that doesn't.
    private func turningShape(in size: CGSize, at time: TimeInterval) -> CGSize? {
        guard turn != nil || hasTurned(to: size) else { return nil }
        return reduceMotion ? size : turn?.shape(at: time) ?? fieldFrame.size
    }

    /// Whether the field was last laid out on its other side.
    private func hasTurned(to size: CGSize) -> Bool {
        fieldFrame.width > 0 && size.width > 0
            && (fieldFrame.width > fieldFrame.height) != (size.width > size.height)
    }

    private struct Turn {
        /// Longer than the system takes to turn the page.
        static let duration: Duration = .milliseconds(700)

        let id = UUID()
        let from: CGSize
        let to: CGSize
        let began: TimeInterval

        /// The shape the colors lie in at this moment, on the way from the one side to the other.
        func shape(at time: TimeInterval) -> CGSize {
            let t = min(1, max(0, (time - began) / 0.6))
            let done = t * t * (3 - 2 * t)
            return CGSize(
                width: from.width + (to.width - from.width) * done,
                height: from.height + (to.height - from.height) * done)
        }
    }

    /// Reduce Motion, Low Power Mode and a still field get no beat response at all.
    private var canRespondToBeat: Bool {
        answersBeat && !savesPower
    }

    /// While the field rests to save power it keeps the shape the last beat gave it.
    private var answersBeat: Bool { levels != nil && motionEnabled && !reduceMotion }

    /// Advances the shared beat response for this frame. Fields that can't respond keep its phase, unswollen and
    /// in their usual colors, so every backdrop for the song stays in step.
    private func beatFrame(at time: TimeInterval, responds: Bool) -> (phaseOffset: TimeInterval, look: AmbientBeatLook)
    {
        let beat = AmbientMemo.beat
        guard responds, let levels else {
            // Saving power begins in the middle of a song: the field stops as it is, without a jump in its colors.
            return (
                beat.phaseOffset,
                savesPower && answersBeat ? beat.look(colors: beatColors ?? AmbientBeatColors.current) : .still
            )
        }
        beat.advance(levels.ambientLevels(at: time), at: time, motionSpeed: motion.speed(at: time))
        return (beat.phaseOffset, beat.look(colors: beatColors ?? AmbientBeatColors.current))
    }

    /// The cover changed to the one the card in front stood for: its field grows out of that card.
    private func spreadFromCard(old: AmbientCardWatch, new: AmbientCardWatch, appearance: AmbientAppearance) {
        #if DEBUG
        if AmbientSpreadTrace.isOn, new.artworkURL != old.artworkURL {
            AmbientSpreadTrace.log(
                "SPREADTRACE cover \(old.artworkURL?.lastPathComponent ?? "none") -> \(new.artworkURL?.lastPathComponent ?? "none"); card \(old.card?.artworkURL?.lastPathComponent ?? "none") at \(old.card?.frame ?? .null), now \(place?.cardFrameNow?() ?? .null); field \(fieldFrame)"
            )
        }
        #endif
        guard new.artworkURL != old.artworkURL, new.artworkURL != nil, let card = old.card,
            card.artworkURL == new.artworkURL, isVisible, scenePhase == .active, !reduceMotion,
            fieldFrame.width > 0
        else { return }
        // The card may have been scrolled since it last said where it was.
        let onScreen = place?.cardFrameNow?() ?? card.frame
        guard onScreen.intersects(fieldFrame) else { return }
        let origin = onScreen.offsetBy(dx: -fieldFrame.minX, dy: -fieldFrame.minY)
        let now = ProcessInfo.processInfo.systemUptime
        spreadFrom = (origin, now)
        // The new colors may have begun fading in a moment ago, in this same update.
        if var composition = blend {
            composition.spreadFadeJustBegun(from: origin, at: now)
            blend = composition
        }
        // The card had this cover's texture made already, so the field that grows is the finished one.
        let source = AmbientArtworkSource(
            url: new.artworkURL, revision: ArtworkPipeline.shared.decodedImageRevision(for: new.artworkURL)
        )
        #if DEBUG
        if AmbientSpreadTrace.isOn {
            AmbientSpreadTrace.log(
                "SPREADTRACE spreads from \(origin); texture ready \(AmbientMemo.texture(for: source) != nil), already loaded \(loadedSource == source)"
            )
        }
        #endif
        if loadedSource != source, let ready = AmbientMemo.texture(for: source) {
            texture = ready
            loadedSource = source
            present(AmbientScene(texture: ready, appearance: latestAppearance ?? appearance))
        }
    }

    /// Where a scene arriving now grows from: the card its cover stood on, if that was a moment ago.
    private func spreadOrigin(at time: TimeInterval) -> CGRect? {
        guard let spreadFrom, time - spreadFrom.at < 2 else { return nil }
        return spreadFrom.origin
    }

    private func appearance(for colors: ArtworkPalette) -> AmbientAppearance {
        Self.appearance(for: colors, in: environment, dimming: dimming, legibilityRegion: legibilityRegion)
    }

    static func appearance(
        for colors: ArtworkPalette, in environment: EnvironmentValues, dimming: Double, legibilityRegion: CGRect
    ) -> AmbientAppearance {
        let background = colors.background.resolve(in: environment)
        let foreground = colors.primaryText.resolve(in: environment)
        let backgroundColor = AmbientColorTreatment.RGB(
            red: Double(background.red), green: Double(background.green), blue: Double(background.blue)
        )
        let foregroundLuminance = AmbientColorTreatment.RGB(
            red: Double(foreground.red), green: Double(foreground.green), blue: Double(foreground.blue)
        ).luminance
        return AmbientAppearance(
            fallbackColors: AmbientColorTreatment.paletteColors(from: backgroundColor),
            foregroundLuminance: foregroundLuminance,
            shadeColor: AmbientColorTreatment.legibilityShade(
                from: backgroundColor, foregroundLuminance: foregroundLuminance),
            dimming: dimming, legibilityRegion: legibilityRegion
        )
    }

    private func pause(appearance: AmbientAppearance) {
        let now = ProcessInfo.processInfo.systemUptime
        if stillFrame == nil {
            let composition = blend ?? AmbientBlend(scene: AmbientScene(texture: texture, appearance: appearance))
            stillFrame = AmbientStillFrame(
                contributions: composition.contributions(at: now, progress: crossfade?.progress(at: now)),
                appearance: appearance, phase: motion.phase(at: now) + AmbientMemo.beat.phaseOffset,
                look: canRespondToBeat ? AmbientMemo.beat.look(colors: beatColors ?? AmbientBeatColors.current) : .still
            )
        }
        motion.setRunning(false, at: now, immediately: true)
        isAdvancing = false
        if activeCrossfadeID == nil { blend?.finish() }
        isCrossFading = false
    }

    private func load(_ request: AmbientLoadRequest, appearance: AmbientAppearance) async {
        guard request.isActive else { return }
        do {
            if grain == nil {
                let image = await AmbientTextureProcessor.shared.grain()
                try Task.checkCancellation()
                grain = image
                AmbientMemo.grain = image
            }
            guard loadedSource != request.source else { return }
            let image: CGImage?
            if let previewCover {
                image = previewCover
            } else if let url = request.source.url {
                image = try await Self.cover(at: url)
            } else {
                image = nil
            }
            let prepared: AmbientTexture?
            if let image {
                prepared = try await AmbientTextureProcessor.shared.prepare(image)
            } else {
                prepared = nil
            }
            try Task.checkCancellation()
            texture = prepared
            loadedSource = request.source
            if previewCover == nil, let prepared { AmbientMemo.store(prepared, for: request.source) }
            present(AmbientScene(texture: prepared, appearance: latestAppearance ?? appearance))
        } catch {
            guard !Task.isCancelled else { return }
            texture = nil
            loadedSource = nil
            present(AmbientScene(texture: nil, appearance: latestAppearance ?? appearance))
        }
    }

    /// The cover, small, for the field. A failed load is tried again a few times while the song is on: one
    /// failure on a weak line left the field a single flat color for the whole song, the palette's, which came
    /// from an earlier load. A copy already decoded at another size, such as the palette's, does as well, since
    /// the field samples the cover at 48 pixels.
    private static func cover(at url: URL) async throws -> CGImage {
        var delay = 1.0
        for attempt in 1...Self.coverAttempts {
            do {
                return try await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: 128)
            } catch {
                if let decoded = [600, 256, 1_200].lazy.compactMap({
                    ArtworkPipeline.shared.cachedDecodedImage(for: url, pixelSize: $0)
                }).first {
                    return decoded
                }
                try Task.checkCancellation()
                logger.notice(
                    "cover failed attempt=\(attempt) error=\((error as NSError).domain, privacy: .public) \((error as NSError).code)"
                )
                if attempt == Self.coverAttempts { throw error }
                try await Task.sleep(for: .seconds(delay))
                delay *= 3
            }
        }
        throw URLError(.cannotDecodeContentData)
    }

    private static let coverAttempts = 4
    private static let logger = Logger(subsystem: "me.joshpatra.songbird", category: "artwork")

    private func present(_ scene: AmbientScene) {
        guard isVisible, scenePhase == .active, !reduceMotion, var composition = blend else {
            blend = AmbientBlend(scene: scene)
            isCrossFading = false
            return
        }
        if activeCrossfadeID != nil {
            // Loading can outlive the view inputs that started it; use the active overlap's state.
            composition.updateTarget(scene)
        } else {
            let now = ProcessInfo.processInfo.systemUptime
            composition.transition(to: scene, at: now, spreadingFrom: spreadOrigin(at: now))
            #if DEBUG
            if AmbientSpreadTrace.isOn {
                AmbientSpreadTrace.log(
                    "SPREADTRACE present texture \(scene.texture != nil) at \(String(format: "%.3f", now)); origin \(spreadOrigin(at: now).map { "\($0)" } ?? "none"); spreading \(composition.spread(at: now) != nil)"
                )
            }
            #endif
        }
        blend = composition
        isCrossFading = activeCrossfadeID == nil
        fadeID = UUID()
    }

    private func beginCrossfade(_ id: UUID, scene: AmbientScene) {
        guard activeCrossfadeID != id else { return }
        if isVisible, scenePhase == .active, !reduceMotion, var composition = blend {
            let now = ProcessInfo.processInfo.systemUptime
            composition.transition(to: scene, at: now, spreadingFrom: spreadOrigin(at: now))
            blend = composition
        } else {
            blend = AmbientBlend(scene: scene)
        }
        activeCrossfadeID = id
        isCrossFading = false
        fadeID = UUID()
    }

    private func updateMotion(_ request: AmbientMotionRequest) async {
        let now = ProcessInfo.processInfo.systemUptime
        motion.setRunning(request.allowsMotion && request.isPlaying, at: now, immediately: !request.allowsMotion)
        if request.allowsMotion { AmbientMemo.motion = motion }
        isAdvancing = request.allowsMotion && motion.isAdvancing(at: now)
        guard isAdvancing, !request.isPlaying else { return }
        do {
            try await Task.sleep(for: .seconds(1))
            try Task.checkCancellation()
            motion.setRunning(false, at: ProcessInfo.processInfo.systemUptime, immediately: true)
            isAdvancing = false
        } catch {
            // Resuming playback preserves the interrupted ramp's current velocity.
        }
    }
}

private struct AmbientStillFrame {
    let contributions: [AmbientContribution]
    let appearance: AmbientAppearance
    let phase: TimeInterval
    let look: AmbientBeatLook
}

struct AmbientArtworkSource: Hashable {
    let url: URL?
    let revision: UInt64
}

#if DEBUG
/// `-SongbirdDebugSpreadTrace`: what the field decides at each change of cover, for the app's own output.
enum AmbientSpreadTrace {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSpreadTrace")

    /// Each picture of a spread: how far it had grown when it was drawn.
    static func drawn(_ fraction: Double?, at time: TimeInterval) {
        guard isOn, let fraction else { return }
        log("SPREADTRACE drawn \(String(format: "%.3f", fraction)) at \(String(format: "%.3f", time))")
    }

    /// To the error stream, which isn't held back in a buffer when the app is ended.
    static func log(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }
}
#endif

/// The cover behind the field and the card in front of it, watched together: when the cover becomes the one the
/// card stood for a moment before, the new field grows out of the card.
private struct AmbientCardWatch: Equatable {
    let artworkURL: URL?
    let card: AmbientPlace.Card?
}

/// The last few prepared covers, the grain and the newest motion, so a backdrop created over another one
/// (a sheet over Now Playing) shows the same textured, moving field from its first frame.
@MainActor
enum AmbientMemo {
    static var grain: CGImage?
    static var motion: AmbientMotion?
    /// One beat response for every backdrop, so a sheet's field opens in step with Now Playing's.
    static let beat = AmbientBeatResponse()
    private static var textures: [(source: AmbientArtworkSource, texture: AmbientTexture)] = []

    static func texture(for source: AmbientArtworkSource) -> AmbientTexture? {
        guard source.url != nil else { return nil }
        return textures.first { $0.source == source }?.texture
    }

    /// The cover's texture, or the one made from it before its revision moved. Every cover's does when the server
    /// signs the app in, a moment after launch: what had been made until then was thrown away, and a card that was
    /// already on screen went back to plain colors until its texture had been made again.
    static func newest(for source: AmbientArtworkSource) -> (source: AmbientArtworkSource, texture: AmbientTexture)? {
        guard source.url != nil else { return nil }
        return textures.first { $0.source == source } ?? textures.first { $0.source.url == source.url }
    }

    static func store(_ texture: AmbientTexture, for source: AmbientArtworkSource) {
        guard source.url != nil else { return }
        textures.removeAll { $0.source.url == source.url }
        textures.insert((source, texture), at: 0)
        if textures.count > 4 { textures.removeLast() }
    }
}

private struct AmbientShading: Equatable {
    let dimming: Double
    let region: CGRect
}

private struct AmbientLoadRequest: Hashable {
    let source: AmbientArtworkSource
    let isActive: Bool
}

private struct AmbientMotionRequest: Hashable {
    let allowsMotion: Bool
    let isPlaying: Bool
}

private struct AmbientFadeRequest: Hashable {
    let id: UUID
    let isActive: Bool
}
