import CoreImage
import ImageIO
import LyricsKit
import Observation
import PlaybackEngine
import QuartzCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Draws the stage's rows as layers. Each row part is its own hosting view, which SwiftUI redraws only when that row
/// changes; every display frame only moves, fades and blends the layers, which the render server composites. The Canvas
/// surface redrew and blurred all visible text on the main thread each frame and ran at 60 Hz on an iPhone 17 Pro.
/// Everything a hosted row draws from the stage. The stage's body also runs for motion and following state, which
/// rows don't draw; replacing ~40 hosted root views then cost 15–20 ms of main thread twice per line on the phone.
struct LyricsLayerContentKey: Equatable {
    let scene: UUID
    let translationRevision: Int
    let translationsAreShown: Bool
    var columnWidth: CGFloat
    /// The words' color. White in the usual style, whatever the cover.
    let color: Color
    /// What the rows without words, such as the credits, are drawn in: it comes with the cover's colors, after the
    /// song's first rows.
    let otherColor: Color
    let contrast: ColorSchemeContrast
    let clock: LyricsStageSymbolClock
    let stageIsVisible: Bool
    let isTabletLayout: Bool
    let lyricScale: CGFloat
    let dynamicTypeSize: DynamicTypeSize
    let loadingReveal: LyricsLoadingReveal?
    let writtenBy: [String]

    /// Whether `other` draws rows differently. Showing or hiding the stage (Up next, the cover) only pauses the rows'
    /// clocks, so their blurred copies stay valid; remaking them all cost ~200 ms per switch on the phone.
    func changesLook(
        from other: Self?, includesLoadingReveal: Bool = true, includesTranslations: Bool = true,
        hasWords: Bool = true
    ) -> Bool {
        guard let other else { return true }
        let translationsChanged =
            translationRevision != other.translationRevision
            || translationsAreShown != other.translationsAreShown
        return scene != other.scene || (includesTranslations && translationsChanged) || columnWidth != other.columnWidth
            || (hasWords ? color != other.color : otherColor != other.otherColor) || contrast != other.contrast
            || isTabletLayout != other.isTabletLayout
            || lyricScale != other.lyricScale || dynamicTypeSize != other.dynamicTypeSize
            || (includesLoadingReveal && loadingReveal != other.loadingReveal) || writtenBy != other.writtenBy
    }

    /// Whether only the lines' width differs, as after a turn of the phone.
    func onlyWidthChanges(from other: Self?) -> Bool {
        guard var other, columnWidth != other.columnWidth else { return false }
        other.columnWidth = columnWidth
        return other == self
    }

    /// Whether only the stage's visibility differs, which rows don't draw: replacing every row's content on each
    /// switch to Up next re-laid out and redrew all their text (~240 ms per switch on the phone).
    func onlyVisibilityChanges(from other: Self?, includesLoadingReveal: Bool = true, hasWords: Bool = true) -> Bool {
        guard let other, stageIsVisible != other.stageIsVisible,
            !changesLook(from: other, includesLoadingReveal: includesLoadingReveal, hasWords: hasWords)
        else { return false }
        return clock == other.clock
    }
}

/// Reads the clock in its own body, like `LyricsStageSurface`, so the clock's updates don't rebuild the stage.
struct LyricsLayerStageSurface: View {
    let scene: LyricsStageScene
    let mounted: [Int]
    let clockSource: LyricsClockSource
    let paused: Bool
    let motionIsRunning: Bool
    let onTransportChange: @MainActor () -> Void
    let contentKey: LyricsLayerContentKey
    var mayBeSmall = false
    let makePart: @MainActor (Int, LyricsLineContent.Parts) -> AnyView

    var body: some View {
        let clock = clockSource.clock
        LyricsLayerSurface(
            scene: scene, mounted: mounted, isRunning: !(paused || (clock.anchor.rate == 0 && !motionIsRunning)),
            contentKey: contentKey, mayBeSmall: mayBeSmall, makePart: makePart
        )
        .padding(.horizontal, -max(LyricsDrawingRoom.leading, LyricsDrawingRoom.trailing))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: clock.anchor.rate) { onTransportChange() }
    }
}

struct LyricsLayerSurface: UIViewRepresentable {
    let scene: LyricsStageScene
    let mounted: [Int]
    let isRunning: Bool
    let contentKey: LyricsLayerContentKey
    /// The page can show the rows at less than half the size they are drawn at.
    let mayBeSmall: Bool
    /// Rebuilt each time the stage's body runs; hosted rows take it only when `contentKey` changes.
    let makePart: @MainActor (Int, LyricsLineContent.Parts) -> AnyView

    func makeUIView(context: Context) -> LyricsLayerSurfaceView { LyricsLayerSurfaceView() }

    func updateUIView(_ view: LyricsLayerSurfaceView, context: Context) {
        view.update(
            scene: scene, mounted: mounted, isRunning: isRunning, contentKey: contentKey, mayBeSmall: mayBeSmall,
            makePart: makePart)
    }

    static func dismantleUIView(_ view: LyricsLayerSurfaceView, coordinator: ()) { view.stop() }
}

@MainActor
final class LyricsLayerSurfaceView: UIView {
    private struct Key: Hashable {
        let row: Int
        let part: LyricsLineContent.Parts
    }

    private var scene: LyricsStageScene?
    private var parts: [Key: LyricsLayerPartView] = [:]
    private var makePart: (@MainActor (Int, LyricsLineContent.Parts) -> AnyView)?
    private var contentKey: LyricsLayerContentKey?
    private var mayBeSmall = false
    private var link: CADisplayLink?
    private var tickIsScheduled = false
    private var isStopped = false
    /// Whether the stage wants frames (playback or motion); entrances also run the link while they play.
    private var stageIsRunning = false
    private var sweepGovernor = LyricsSweepGovernor()
    private var lastFrameTimestamp: CFTimeInterval = 0
    /// The rows last asked for, to build them again should the surface return to a window.
    private var mountedRows: [Int] = []
    /// The hosted rows were let go when the surface left its window.
    private var rowsWereLetGo = false
    /// Another song's rows in this same surface.
    private let retired = LyricsRetiredRows()
    /// Rows still laid out for the last width, nearest first: a turn of the phone lays out what is on screen at
    /// once and these a few a frame.
    private var late: [Key] = []
    private var lateTask: Task<Void, Never>?
    private let rowsView = UIView()
    private let fade = CAGradientLayer()

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        rowsView.isUserInteractionEnabled = false
        addSubview(retired)
        addSubview(rowsView)
        rowsView.layer.mask = fade
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(
        scene: LyricsStageScene, mounted: [Int], isRunning: Bool, contentKey: LyricsLayerContentKey, mayBeSmall: Bool,
        makePart: @escaping @MainActor (Int, LyricsLineContent.Parts) -> AnyView
    ) {
        let previousContentKey = self.contentKey
        self.contentKey = contentKey
        self.mayBeSmall = mayBeSmall
        isStopped = false
        if self.scene !== scene {
            if !LyricsFirstRows.areSpread || self.scene == nil || !retired.take(Array(parts.values)) {
                parts.values.forEach {
                    $0.discard()
                    $0.removeFromSuperview()
                }
            }
            parts = [:]
            late = []
            self.scene = scene
        }
        self.makePart = makePart
        mountedRows = mounted
        guard !rowsWereLetGo else {
            stageIsRunning = isRunning
            return
        }
        var wanted: Set<Key> = []
        for row in mounted where scene.entries.indices.contains(row) {
            for part in scene.parts(at: row) { wanted.insert(Key(row: row, part: part)) }
        }
        for (key, view) in parts where !wanted.contains(key) {
            view.discard()
            view.removeFromSuperview()
            parts[key] = nil
        }
        #if DEBUG
        let contentChanged = contentKey != previousContentKey
        let contentStarted = CACurrentMediaTime()
        defer { LyricsCostTrace.log("ROWS \(wanted.count) changed=\(contentChanged)", since: contentStarted) }
        #endif
        let wasLate = Set(late)
        let widthIsAllThatChanged = contentKey.onlyWidthChanges(from: previousContentKey)
        late = []
        for key in wanted {
            if let view = parts[key] {
                view.hasSpareRoom = mayBeSmall
                let hasWords = scene.entries[key.row].row != nil
                // Loading reveal is passed only to the first row, so other rows keep their content and copies.
                // Translations are drawn by their own layers alone; a line's layer keeps its content, its word
                // sweep and its copies through their coming and going.
                let lookChanged = contentKey.changesLook(
                    from: previousContentKey, includesLoadingReveal: key.row == 0,
                    includesTranslations: key.part == .translation, hasWords: hasWords
                )
                let rowChanged =
                    lookChanged || contentKey.clock != previousContentKey?.clock
                    || contentKey.stageIsVisible != previousContentKey?.stageIsVisible
                let onlyVisibility = contentKey.onlyVisibilityChanges(
                    from: previousContentKey, includesLoadingReveal: key.row == 0, hasWords: hasWords
                )
                // Hiding the stage leaves rows as drawn; showing it updates only rows last drawn while hidden.
                let skips = onlyVisibility && (!contentKey.stageIsVisible || view.drawnWhileVisible)
                if skips || !rowChanged {
                    if wasLate.contains(key) { late.append(key) }
                } else if LyricsFirstRows.areSpread, widthIsAllThatChanged, isFar(key.row, in: scene) {
                    late.append(key)
                } else {
                    view.update(makePart(key.row, key.part), keepsCopies: !lookChanged && !wasLate.contains(key))
                    view.drawnWhileVisible = contentKey.stageIsVisible
                }
            } else {
                let view = LyricsLayerPartView(
                    content: makePart(key.row, key.part), scalesWithText: key.part.contains(.text),
                    initialBlur: scene.partAppearance(at: key.row, part: key.part).blur
                )
                view.onCopiesInvalidated = { [weak self] in self?.scheduleTick(after: 0.3) }
                view.hasSpareRoom = mayBeSmall
                view.drawnWhileVisible = contentKey.stageIsVisible
                rowsView.addSubview(view)
                parts[key] = view
            }
        }
        // Rows whose look changed may have changed height, and are measured from here, with their new content in
        // place. A display frame that ran between the stage's change and this update measured the old content and
        // cleared the request, which left lines sitting on top of their translations (simulator).
        if previousContentKey != nil, contentKey.changesLook(from: previousContentKey, includesLoadingReveal: false) {
            scene.invalidateMeasurements()
        }
        stageIsRunning = isRunning
        setRunning(isRunning && contentKey.stageIsVisible)
        tick()
        if !late.isEmpty { layOutLateRows(in: scene) }
    }

    /// More than a screen away: also what a taller screen is about to show is laid out at once.
    private func isFar(_ row: Int, in scene: LyricsStageScene) -> Bool {
        let frame = scene.model.frame(at: row)
        let height = scene.viewport.height
        return frame.maxY < -height || frame.minY > height * 2
    }

    private func layOutLateRows(in scene: LyricsStageScene) {
        let middle = scene.viewport.height / 2
        let distances = Dictionary(
            uniqueKeysWithValues: late.map { ($0, abs(scene.model.frame(at: $0.row).midY - middle)) })
        late.sort { (distances[$0] ?? 0, $0.row) < (distances[$1] ?? 0, $1.row) }
        guard lateTask == nil else { return }
        lateTask = Task { @MainActor [weak self] in
            while (try? await Task.sleep(for: .milliseconds(LyricsRowBatches.pause(after: LyricsRowBatches.size))))
                != nil
            {
                guard let self, !late.isEmpty, !rowsWereLetGo, let scene = self.scene, let makePart = self.makePart
                else { break }
                // Not under the turn itself: its motion takes half a second, and nobody scrolls a screen in that.
                if scene.stillness?.isMoving == true { continue }
                for key in late.prefix(LyricsRowBatches.size) {
                    guard let view = parts[key] else { continue }
                    view.update(makePart(key.row, key.part))
                    view.drawnWhileVisible = contentKey?.stageIsVisible == true
                    scene.needsMeasurement[key.row] = true
                }
                late.removeFirst(min(LyricsRowBatches.size, late.count))
                scheduleTick(after: 0)
            }
            self?.lateTask = nil
        }
    }

    func stop() {
        isStopped = true
        stageIsRunning = false
        setRunning(false)
    }

    /// A hosted row that leaves its window is drawn once more by SwiftUI, and when Now Playing closes that was every
    /// row, each then thrown away: most of a 300–400 ms stall just after each close (device trace). The
    /// rows are let go before that; a surface that returns to a window builds them again. When only the song changes,
    /// and Now Playing stays, they go to the page instead, which lets go of them later.
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        guard newWindow == nil, window != nil, !parts.isEmpty else { return }
        if LyricsFirstRows.areSpread, scene?.stillness?.retiredRows?.take(Array(parts.values)) == true {
            #if DEBUG
            if LyricsCostTrace.isOn { print("ROWS handed over \(parts.count)") }
            #endif
            parts = [:]
            late = []
            rowsWereLetGo = true
            setRunning(false)
            return
        }
        #if DEBUG
        if LyricsCostTrace.isOn { print("ROWS let go \(parts.count)") }
        let removalStarted = CACurrentMediaTime()
        #endif
        parts.values.forEach {
            $0.discard()
            $0.removeFromSuperview()
        }
        #if DEBUG
        LyricsCostTrace.log("ROWS removed \(parts.count)", since: removalStarted)
        let releaseStarted = CACurrentMediaTime()
        #endif
        parts = [:]
        late = []
        #if DEBUG
        LyricsCostTrace.log("ROWS released", since: releaseStarted)
        #endif
        rowsWereLetGo = true
        setRunning(false)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, rowsWereLetGo, let scene, let contentKey, let makePart else { return }
        #if DEBUG
        if LyricsCostTrace.isOn { print("ROWS built again \(mountedRows.count)") }
        #endif
        rowsWereLetGo = false
        update(
            scene: scene, mounted: mountedRows, isRunning: stageIsRunning, contentKey: contentKey,
            mayBeSmall: mayBeSmall, makePart: makePart)
    }

    /// Moves the current line's word sweep on with this display frame, or skips this frame while frames run late.
    func advanceFrame(_ link: CADisplayLink) {
        let frameDuration = link.targetTimestamp - link.timestamp
        let frameWasLate = lastFrameTimestamp > 0 && link.timestamp - lastFrameTimestamp > frameDuration * 1.5
        lastFrameTimestamp = link.timestamp
        #if DEBUG
        let interval = sweepGovernor.interval
        defer { if sweepGovernor.interval != interval { print("SWEEP every \(sweepGovernor.interval) frames") } }
        #endif
        if sweepGovernor.shouldAdvance(frameWasLate: frameWasLate) { scene?.frameDriver.advance() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        rowsView.frame = bounds
        tick()
    }

    private func setRunning(_ running: Bool) {
        if running, link == nil {
            let link = CADisplayLink(
                target: LyricsLayerSurfaceTarget(view: self), selector: #selector(LyricsLayerSurfaceTarget.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !running, let link {
            link.invalidate()
            self.link = nil
            lastFrameTimestamp = 0
        }
    }

    /// One display frame: measure rows that changed, advance the motion model, then place every visible part.
    func tick() {
        guard !isStopped, !rowsWereLetGo, contentKey?.stageIsVisible == true else {
            setRunning(false)
            return
        }
        guard let scene, scene.viewport.width > 0, scene.viewport.height > 0 else { return }
        #if DEBUG
        let tickStarted = CACurrentMediaTime()
        defer { LyricsCostTrace.log("FRAME", since: tickStarted) }
        #endif
        let time = PlaybackTimingAnchor.currentHostTime
        scene.measure(at: time) { [parts] index in
            // A translated row is as tall as its translation's layer, which is laid out with the line above it.
            if let translation = parts[Key(row: index, part: .translation)] { return translation.drawnHeight }
            let main = parts[Key(row: index, part: .all)] ?? parts[Key(row: index, part: .text)]
            return main?.drawnHeight
        }
        scene.model.advance(to: time)
        let side = max(LyricsDrawingRoom.leading, LyricsDrawingRoom.trailing)
        let height = scene.viewport.height
        let margin = max(80, LyricsDrawingRoom.top + LyricsDrawingRoom.bottom)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateFade(scene)
        let linesAreMoving = scene.model.isMoving
        // Rows half a screen past either edge are placed too, so their blurred copies exist before they scroll in
        // (lines entering at the edges had no blur).
        let preparing = max(margin, height / 2)
        var isRevealing = false
        var drewSweep = false
        // Rows whose blurred copies are due, nearest the middle first.
        var due: [(distance: CGFloat, view: LyricsLayerPartView, isUrgent: Bool)] = []
        for (key, view) in parts {
            let frame = scene.model.frame(at: key.row)
            let near = frame.maxY > -preparing && frame.minY < height + preparing
            let distance = abs(frame.midY - height / 2)
            view.isHidden = !near
            if distance > height * 4 { view.dropCopies() }
            // Copies are made ahead for every row within two screens, blurred or not, so a tap on a line (or one after
            // scrolling) finds the rows around it ready (after a tap the rows went blocky or sharp).
            if distance < height * 2, view.needsCopies {
                due.append((distance, view, near && view.showsBlurWithoutCopies))
            }
            guard near else { continue }
            let appearance = scene.partAppearance(at: key.row, part: key.part)
            let reveal = view.reveal(scene.revealPlans[key.row], at: time)
            // A translation also arrives and leaves on its own layer, with the rest of the song's translations.
            let wave = key.part == .translation ? scene.translationWave.pose(row: key.row, at: time) : nil
            isRevealing = isRevealing || reveal.isAnimating || wave?.isAnimating == true
            if view.place(
                at: CGPoint(
                    x: side + frame.minX - LyricsDrawingRoom.leading,
                    y: frame.minY - LyricsDrawingRoom.top + reveal.offset + (wave?.offset ?? 0)
                ),
                opacity: Float(appearance.opacity) * reveal.opacity * (wave?.opacity ?? 1), blur: appearance.blur,
                isCurrent: scene.isCurrent(at: key.row), time: time
            ) {
                drewSweep = true
            }
        }
        // One row's copies per frame, none in a frame that drew the sweep's stills. While lines move only a shown,
        // blurred row with no copies at all gets them, since it uses the static fallback blur meanwhile.
        if !drewSweep, let next = due.filter({ !linesAreMoving || $0.isUrgent }).min(by: { $0.distance < $1.distance })
        {
            next.view.prepareCopies()
        }
        // An entrance plays on the display link even while the stage is otherwise still.
        setRunning(stageIsRunning || isRevealing)
        CATransaction.commit()
        scene.finishFrame()
        // Paused lyrics have no display link; tick again until every visible blurred copy exists.
        if link == nil, !due.isEmpty || parts.values.contains(where: \.isWaitingForBlur) {
            scheduleTick(after: 0.08)
        }
    }

    private func scheduleTick(after delay: TimeInterval) {
        guard !isStopped, contentKey?.stageIsVisible == true, !tickIsScheduled else { return }
        tickIsScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.tickIsScheduled = false
            self?.tick()
        }
    }

    /// Today's top and bottom edge fades; the top one appears as the lyrics scroll when they start at the top.
    private func updateFade(_ scene: LyricsStageScene) {
        let size = scene.viewport
        let bottomFadeHeight = max(86, scene.controlsHeight)
        let fadeScale = min(1, size.height / (56 + bottomFadeHeight))
        let top = 56 * fadeScale / max(1, size.height)
        let bottom = bottomFadeHeight * fadeScale / max(1, size.height)
        let topStrength = scene.startsAtTop ? min(1, max(0, scene.model.scrollOffset / 24)) : 1
        #if DEBUG
        let masks = LyricsDebug.masksEdges
        #else
        let masks = true
        #endif
        fade.frame = bounds
        fade.colors = [
            UIColor.black.withAlphaComponent(masks ? 1 - topStrength : 1).cgColor,
            UIColor.black.cgColor, UIColor.black.cgColor,
            UIColor.black.withAlphaComponent(masks && scene.fadesBottomEdge ? 0 : 1).cgColor,
        ]
        fade.locations = [0, NSNumber(value: Double(top)), NSNumber(value: Double(1 - bottom)), 1]
    }
}

// CADisplayLink retains its target; the weak reference lets the surface go away with its view.
@MainActor
private final class LyricsLayerSurfaceTarget: NSObject {
    weak var view: LyricsLayerSurfaceView?

    init(view: LyricsLayerSurfaceView) { self.view = view }

    @objc func tick(_ link: CADisplayLink) {
        guard let view else {
            link.invalidate()
            return
        }
        view.advanceFrame(link)
        view.tick()
    }
}

/// Read only by the hosted wrapper; steady fallback blur never drives per-frame SwiftUI updates.
@Observable
@MainActor
private final class LyricsLayerFallbackBlurState {
    var radius: CGFloat

    init(radius: CGFloat) { self.radius = radius }
}

private struct LyricsLayerFallbackBlur: View {
    let content: AnyView
    let state: LyricsLayerFallbackBlurState

    var body: some View {
        content.blur(radius: state.radius)
            // The hosting view can be larger than the row (`LyricsLayerPartView.hasSpareRoom`).
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Rows of a song that has gone. They leave the screen now and memory later: thrown away in the skip's own turn they
/// were a tenth of its stall on the phone, and with them went the lyric font, which Core Text then set up again for the
/// new song's first row (in-app stall stacks). Kept a moment, they hold the font for the new rows, and they go a few a
/// frame once the new song's first screen is in.
@MainActor
final class LyricsRetiredRows: UIView {
    private var rows: [LyricsLayerPartView] = []
    private var task: Task<Void, Never>?
    /// Now Playing is on its way out, so nothing may be left here to be drawn once more.
    private var isLeaving = false

    init() {
        super.init(frame: .zero)
        isHidden = true
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// False when the rows have to go at once.
    fileprivate func take(_ views: [LyricsLayerPartView]) -> Bool {
        guard window != nil, !isLeaving, !NowPlayingDebugSkip.skips("retiredRows") else { return false }
        for view in views {
            view.isHidden = true
            addSubview(view)
        }
        rows.append(contentsOf: views)
        guard task == nil else { return true }
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: LyricsFirstRows.retiredRowsWait)
            while !Task.isCancelled, let self, !rows.isEmpty {
                let count = min(LyricsFirstRows.retiredRowsPerFrame, rows.count)
                Self.letGo(rows.suffix(count))
                rows.removeLast(count)
                guard await LyricsReveal.waitForLayout(frames: 1) else { break }
            }
            // A cancelled one belongs to a page that closed, which has cleared it already.
            if !Task.isCancelled { self?.task = nil }
        }
        return true
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        isLeaving = newWindow == nil
        guard isLeaving else { return }
        task?.cancel()
        task = nil
        Self.letGo(rows[...])
        rows = []
    }

    private static func letGo(_ views: ArraySlice<LyricsLayerPartView>) {
        views.forEach {
            $0.discard()
            $0.removeFromSuperview()
        }
    }
}

/// One row part: its live hosting view, plus copies blurred in today's 1.25 pt steps that are blended by opacity,
/// because iOS has no public animated layer blur.
@MainActor
private final class LyricsLayerPartView: UIView {
    private nonisolated static let blurStep: CGFloat = 1.25
    private nonisolated static let levels = 4
    private static let spareRoom: CGFloat = 4_000
    // CIContext is documented as safe to use from any thread; only the blur work below touches it.
    private nonisolated(unsafe) static let context = CIContext(options: [.cacheIntermediates: false])
    private let host: UIHostingController<AnyView>
    /// The renderer must never include the live wrapper's fallback blur.
    private var snapshotContent: AnyView
    private let fallbackBlur: LyricsLayerFallbackBlurState
    private var blurred: [CALayer] = []
    private var blurredAreCurrent = false
    private var changedAt: CFTimeInterval = 0
    /// Backoff after an empty offscreen render; displayed copies remain untouched while waiting.
    private var settlesAt: CFTimeInterval = 0
    private var blankSnapshots = 0
    private var blurTask: Task<Void, Never>?
    private var blurGeneration: UInt64 = 0
    private var blurTaskID: UUID?
    private var wantsBlur = false
    private var blurSteps: CGFloat = 0
    private var sweepVisibility: Float = 0
    /// Copies for the row's sizes as current and not current, so a row that stops being current reuses the copies
    /// it had before instead of snapshotting again.
    private var copiesBySize: [CGSize: [CGImage]] = [:]

    /// Whether the row's content was last made with the stage visible (its clocks running).
    var drawnWhileVisible = true
    /// A canvas shown at less than half its size is drawn only as far as its hosting view's own size on the screen
    /// and 128 points more, which cut the ends off long lines. With room to spare in the hosting view, the whole row
    /// lies within that.
    var hasSpareRoom = false {
        didSet { if hasSpareRoom != oldValue { placeHost() } }
    }
    var onCopiesInvalidated: (@MainActor () -> Void)?

    /// Shown with a blur whose copies aren't made yet.
    var isWaitingForBlur: Bool { !isHidden && wantsBlur && !blurredAreCurrent }

    /// Copies for the row's look aren't made yet, and making them may start now.
    var needsCopies: Bool {
        let now = CACurrentMediaTime()
        return !blurredAreCurrent && blurTask == nil && now - changedAt > 0.05 && now >= settlesAt
    }

    /// Shown blurred with no copies at its size, even earlier ones.
    var showsBlurWithoutCopies: Bool { wantsBlur && !hasCopies }

    private var hasCopies: Bool { blurred.count == Self.levels && blurred.first?.frame.size == bounds.size }

    /// The row's word sweep on Core Animation, when it is a timed line.
    private let sweepSink: LyricsLayerSweepSink
    /// Offscreen 1× layout must never publish poses or scale into the live screen renderer.
    private let snapshotSink: LyricsLayerSweepSink
    private let sweep = LyricsLayerSweep()
    private var appliedScale: LyricsLayerScale?
    private var revealPlan: LyricsRevealPlan?
    private var revealStart: CFTimeInterval = 0
    private var revealFrom: (opacity: Float, offset: CGFloat) = (1, 0)
    private var revealNow: (opacity: Float, offset: CGFloat) = (1, 0)
    /// Only the lyric text changes size; a singer label or translation on its own part stays put.
    private let scalesWithText: Bool

    init(content: AnyView, scalesWithText: Bool, initialBlur: CGFloat) {
        self.scalesWithText = scalesWithText
        let sweepSink = LyricsLayerSweepSink()
        self.sweepSink = sweepSink
        let snapshotSink = LyricsLayerSweepSink()
        self.snapshotSink = snapshotSink
        let liveContent = Self.hosted(content, sweepSink: sweepSink)
        self.snapshotContent = Self.hosted(content, sweepSink: snapshotSink)
        let radius = min(CGFloat(Self.levels) * Self.blurStep, max(0, initialBlur))
        let fallbackBlur = LyricsLayerFallbackBlurState(radius: radius > Self.blurStep * 0.04 ? radius : 0)
        self.fallbackBlur = fallbackBlur
        host = UIHostingController(
            rootView: AnyView(LyricsLayerFallbackBlur(content: liveContent, state: fallbackBlur)))
        host.sizingOptions = .intrinsicContentSize
        host.safeAreaRegions = []
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.anchorPoint = .zero
        // A hosting view starts with the system's background. A row made while the phone turns is made inside UIKit's
        // animation of the turn, which faded that background away: each new line lay on a dark box.
        UIView.performWithoutAnimation { host.view.backgroundColor = .clear }
        host.view.isUserInteractionEnabled = false
        addSubview(host.view)
        layer.addSublayer(sweep.layer)
        changedAt = CACurrentMediaTime()
        // Before this, after a screenshot every line but the current one stayed sharp for good. Copies are
        // made fresh after a screenshot and whenever the app becomes active again.
        for name in [UIApplication.userDidTakeScreenshotNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(remakeCopies), name: name, object: nil)
        }
    }

    @objc private func remakeCopies() {
        copiesBySize.removeAll()
        blankSnapshots = 0
        invalidateBlur()
        settlesAt = changedAt + 0.3
        onCopiesInvalidated?()
    }

    /// The row's entrance this frame, played from the stage's plan with the same curves SwiftUI used.
    func reveal(
        _ plan: LyricsRevealPlan?, at time: CFTimeInterval
    ) -> (opacity: Float, offset: CGFloat, isAnimating: Bool) {
        guard let plan else { return (1, 0, false) }
        let target: (opacity: Float, offset: CGFloat) = (plan.isShown ? 1 : 0, plan.offset)
        if plan != revealPlan {
            // A row's first plan starts where it says; later ones animate from wherever the row is.
            revealFrom = revealPlan == nil ? target : revealNow
            revealPlan = plan
            revealStart = time
        }
        let elapsed = time - revealStart
        let opacityProgress = plan.opacity?.progress(after: elapsed) ?? 1
        let movementProgress = plan.movement?.progress(after: elapsed) ?? 1
        revealNow = (
            revealFrom.opacity + (target.opacity - revealFrom.opacity) * Float(opacityProgress),
            revealFrom.offset + (target.offset - revealFrom.offset) * CGFloat(movementProgress)
        )
        return (revealNow.opacity, revealNow.offset, opacityProgress < 1 || movementProgress < 1)
    }

    /// The line's size around its text's edge, sprung like SwiftUI's `spring(response: 0.89, dampingFraction: 0.88)`.
    /// The row's text, its blurred copies and its sweep all scale together.
    private func applyScale() {
        guard scalesWithText, let target = sweepSink.scale, target != appliedScale else { return }
        let previous = appliedScale
        appliedScale = target
        let transform = CATransform3DConcat(
            CATransform3DConcat(
                CATransform3DMakeTranslation(-target.anchor.x, -target.anchor.y, 0),
                CATransform3DMakeScale(target.value, target.value, 1)
            ),
            CATransform3DMakeTranslation(target.anchor.x, target.anchor.y, 0)
        )
        let from = layer.presentation()?.sublayerTransform ?? layer.sublayerTransform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = transform
        CATransaction.commit()
        guard target.animates, let previous, previous.value != target.value else { return }
        let spring = CASpringAnimation(keyPath: "sublayerTransform")
        let stiffness = pow(2 * .pi / LyricsStyle.softSizeResponse, 2)
        spring.mass = 1
        spring.stiffness = stiffness
        spring.damping = 2 * LyricsStyle.softSizeDamping * sqrt(stiffness)
        spring.fromValue = NSValue(caTransform3D: from)
        spring.toValue = NSValue(caTransform3D: transform)
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "scale")
    }

    private static func hosted(_ content: AnyView, sweepSink: LyricsLayerSweepSink) -> AnyView {
        AnyView(
            content
                .environment(\.lyricsLayerSweep, sweepSink)
                .coordinateSpace(.named(LyricsLayerSweepSink.space))
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The part's drawn height, drawing room included, once SwiftUI has laid it out.
    var drawnHeight: CGFloat? {
        let size = host.view.intrinsicContentSize
        return size.height > 0 && size.height != UIView.noIntrinsicMetric ? size.height : nil
    }

    /// New content (translations, colors, following on or off) can change how the row looks, so its copies are made
    /// again; the earlier ones show meanwhile. Between content changes a row looks the same whenever it isn't
    /// current, so its copies stay valid until its size changes. Before this, after a tap, rows entering had no
    /// blur for over a second; every tap and every scroll changes the content, and copies waited 1.5 s after it.
    func update(_ content: AnyView, keepsCopies: Bool = false) {
        snapshotContent = Self.hosted(content, sweepSink: snapshotSink)
        let liveContent = Self.hosted(content, sweepSink: sweepSink)
        host.rootView = AnyView(LyricsLayerFallbackBlur(content: liveContent, state: fallbackBlur))
        guard !keepsCopies else { return }
        copiesBySize.removeAll()
        invalidateBlur()
        settlesAt = 0
        blankSnapshots = 0
    }

    func invalidateBlur() {
        blurGeneration &+= 1
        blurTask?.cancel()
        blurTask = nil
        blurTaskID = nil
        blurredAreCurrent = false
        changedAt = CACurrentMediaTime()
    }

    /// Returns whether it snapshotted the row for its blurred copies, which costs 8–15 ms of main thread on an iPhone 17 Pro.
    /// Frees a distant row's copies; it makes them again as it comes near.
    func dropCopies() {
        guard !blurred.isEmpty || !copiesBySize.isEmpty || blurTask != nil else { return }
        blurred.forEach { $0.removeFromSuperlayer() }
        blurred = []
        copiesBySize.removeAll()
        invalidateBlur()
    }

    /// Empties the row before it is taken out of the window for good. A hosting view that leaves its window sees its
    /// traits change and SwiftUI draws and measures its content once more; with the line still in it, closing Now
    /// Playing rebuilt every lyric row just to throw it away (a 250 ms stall as the closing animation ended, phone
    /// stall stacks).
    func discard() {
        invalidateBlur()
        host.rootView = AnyView(EmptyView())
    }

    /// Sizes the row to its laid-out content, reusing copies already made at that size.
    private func fitSize() {
        let size = host.view.intrinsicContentSize
        guard size.width > 0, size.height > 0, bounds.size != size else { return }
        // Even a cached size must retire work for the previous size before restoring its images.
        invalidateBlur()
        bounds = CGRect(origin: .zero, size: size)
        placeHost()
        if let cached = copiesBySize[size] {
            install(cached, size: size, scale: 1, caching: false)
        }
    }

    private func placeHost() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        // The room is at the trailing end, so a row that begins at the right has none.
        let room = hasSpareRoom && effectiveUserInterfaceLayoutDirection == .leftToRight ? Self.spareRoom : 0
        host.view.frame = CGRect(x: 0, y: 0, width: bounds.width + room, height: bounds.height + room)
    }

    /// Returns whether it drew the sweep's stills, which uses the frame's budget for drawing rows.
    @discardableResult
    func place(at origin: CGPoint, opacity: Float, blur: CGFloat, isCurrent: Bool, time: TimeInterval) -> Bool {
        fitSize()
        layer.position = origin
        layer.opacity = opacity
        applyScale()
        blurSteps = min(CGFloat(Self.levels), max(0, blur / Self.blurStep))
        // The current line eases to sharp through its copies. With none at its size it is sharp at once, as it
        // always was: the stand-in blur would hold it blurred and then let go in one frame.
        #if DEBUG
        if LyricsBlurDump.tracesBlur, isCurrent, blurSteps > 0.04 {
            print(
                String(
                    format: "BLURTRACE current t=%.3f steps=%.2f copies=%d size=%.0fx%.0f sweep=%.2f",
                    PlaybackTimingAnchor.currentHostTime, blurSteps, hasCopies ? 1 : 0, bounds.width, bounds.height,
                    sweep.visibility))
        }
        #endif
        if isCurrent, !hasCopies { blurSteps = 0 }
        #if DEBUG
        if isCurrent, LyricsDebug.sharpensAtOnce { blurSteps = 0 }
        #endif
        wantsBlur = blurSteps > 0.04
        // While the current line sharpens, its sweep already shows through the fading copies, so its first words
        // are seen being sung.
        let sharpens = isCurrent && wantsBlur
        // The current line's sweep stills never wait for the frame's snapshot budget: without them the line shows no
        // sweep.
        let drewSweep = sweep.update(
            sink: sweepSink, time: time, maySnapshot: true, displayScale: traitCollection.displayScale,
            isVisible: (!wantsBlur || sharpens) && opacity > 0.001 && !isHidden
        )
        // A blurring line shows its blurred copies, which are of the hosted row.
        sweepVisibility = wantsBlur && !sharpens ? 0 : sweep.visibility
        if wantsBlur, !sharpens { sweep.layer.isHidden = true }
        applyBlurPresentation()
        return drewSweep
    }

    /// Used both by display frames and image installation, so refreshed contents never spend a frame invisible.
    private func applyBlurPresentation() {
        // Copies of the row's earlier look (before it was current, or before a seek restyled every row) at the same
        // size stand in until fresh ones arrive: blurred, the two looks are alike.
        let ready = hasCopies && (blurredAreCurrent || wantsBlur)
        // Adjacent levels crossfade continuously, including the sharp host at level zero.
        let lower = Int(blurSteps.rounded(.down))
        let fraction = Float(blurSteps - CGFloat(lower))
        #if DEBUG
        if LyricsBlurDump.tracesBlur, wantsBlur {
            print(
                String(
                    format: "BLURTRACE t=%.3f y=%.0f steps=%.2f ready=%d current=%d count=%d sweep=%.2f",
                    PlaybackTimingAnchor.currentHostTime, layer.position.y, blurSteps, ready ? 1 : 0,
                    blurredAreCurrent ? 1 : 0, blurred.count, sweepVisibility))
        }
        #endif
        let sharpWeight: Float = !ready ? 1 : (lower == 0 ? 1 - fraction : 0)
        host.view.layer.opacity = sharpWeight * (1 - sweepVisibility)
        // The sweep is the sharp line too: it shares that weight while copies still show.
        if !sweep.layer.isHidden { sweep.layer.opacity = sharpWeight * sweepVisibility }
        for (index, layer) in blurred.enumerated() {
            let level = index + 1
            if !ready {
                layer.opacity = 0
            } else if level == lower {
                layer.opacity = 1 - fraction
            } else if level == lower + 1 {
                layer.opacity = fraction
            } else {
                layer.opacity = 0
            }
        }
        // Start at the requested amount and hold it until copies exist or the row becomes sharp. Only these
        // transitions update SwiftUI; moving rows continue to blend their cached Core Animation images.
        let needsFallback = wantsBlur && !ready
        let radius = needsFallback ? (fallbackBlur.radius > 0 ? fallbackBlur.radius : blurSteps * Self.blurStep) : 0
        if fallbackBlur.radius != radius {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { fallbackBlur.radius = radius }
            // Resolve the wrapper's transition before exposing its sharp contribution at fractional blur levels.
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }
    }

    /// Draws the row once SwiftUI has laid out its latest content, then blurs the copies off the main thread.
    @discardableResult
    func prepareCopies() -> Bool {
        fitSize()
        let now = CACurrentMediaTime()
        guard needsCopies, bounds.width > 0, bounds.height > 0 else { return false }
        // Capture only the unblurred offscreen content. An empty render must never expose the sharp host beneath
        // existing copies: doing that made rows visibly lighten and redarken during refresh.
        #if DEBUG
        let snapshotStarted = CACurrentMediaTime()
        defer { LyricsCostTrace.log("SNAPSHOT", since: snapshotStarted) }
        #endif
        guard let snapshot = renderedRow() else {
            blankSnapshots += 1
            settlesAt = now + min(8, 0.25 * pow(2, Double(blankSnapshots)))
            return true
        }
        let source = snapshot.image
        let sourceScale = snapshot.scale
        let generation = blurGeneration
        let taskID = UUID()
        blurTaskID = taskID
        let size = bounds.size
        blurTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            // An empty snapshot (a row caught before it faded in) would blur into copies that hide the row.
            let images = Self.isBlank(source) ? [] : Self.blurredImages(source, sourceScale: sourceScale)
            guard !Task.isCancelled else { return }
            #if DEBUG
            LyricsBlurDump.write(source, images)
            #endif
            await MainActor.run { [weak self] in
                guard let self, self.blurTaskID == taskID else { return }
                self.blurTask = nil
                self.blurTaskID = nil
                guard self.blurGeneration == generation, self.bounds.size == size, !Task.isCancelled else { return }
                guard images.count == Self.levels else {
                    // Keep the displayed copies or static fallback while backing off another failed render.
                    self.blankSnapshots += 1
                    self.settlesAt = CACurrentMediaTime() + min(8, 0.25 * pow(2, Double(self.blankSnapshots)))
                    return
                }
                self.blankSnapshots = 0
                self.install(images, size: size, scale: 1)
            }
        }
        return true
    }

    /// The unblurred row drawn off screen at 1×, or nil when that comes out empty.
    private func renderedRow() -> (image: CGImage, scale: CGFloat)? {
        let style: ColorScheme = traitCollection.userInterfaceStyle == .dark ? .dark : .light
        let renderer = ImageRenderer(
            content:
                snapshotContent
                .environment(\.colorScheme, style)
                .environment(\.dynamicTypeSize, DynamicTypeSize(traitCollection.preferredContentSizeCategory) ?? .large)
                .frame(width: bounds.width, height: bounds.height, alignment: .topLeading))
        // The copies are blurred at 1× anyway, so the row is drawn at 1×: a ninth of the pixels of a 3× render, which
        // cost 10–20 ms of main thread per row on the simulator.
        renderer.scale = 1
        renderer.isOpaque = false
        // Whether it came out empty is found off the main thread, with the blur (`prepareCopies`): reading the
        // picture's bytes here was two fifths of what a snapshot cost the main thread in a simulator sample.
        guard let image = renderer.cgImage else { return nil }
        return (image, renderer.scale)
    }

    private func install(_ images: [CGImage], size: CGSize, scale: CGFloat, caching: Bool = true) {
        if caching {
            if copiesBySize.count >= 2, copiesBySize[size] == nil { copiesBySize.removeAll() }
            copiesBySize[size] = images
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if blurred.count != images.count {
            blurred.forEach { $0.removeFromSuperlayer() }
            blurred = images.map { _ in CALayer() }
            blurred.forEach { layer.addSublayer($0) }
            // The sweep stays above the blurred copies.
            layer.addSublayer(sweep.layer)
        }
        for (layer, image) in zip(blurred, images) {
            layer.contents = image
            layer.contentsScale = scale
            layer.frame = CGRect(origin: .zero, size: size)
        }
        blurredAreCurrent = true
        applyBlurPresentation()
        CATransaction.commit()
    }

    private nonisolated static func isBlank(_ image: CGImage) -> Bool {
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
        return !UnsafeBufferPointer(start: bytes, count: CFDataGetLength(data)).contains { $0 != 0 }
    }

    private nonisolated static func blurredImages(_ source: CGImage, sourceScale: CGFloat) -> [CGImage] {
        // The copies are made at 1×: a blurred row doesn't need screen resolution, and it keeps their memory small.
        let input = CIImage(cgImage: source)
            .transformed(by: CGAffineTransform(scaleX: 1 / sourceScale, y: 1 / sourceScale))
        let extent = input.extent.integral
        let space = source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return (1...levels).compactMap { level in
            // Core Image works in pixels, here the same as SwiftUI's points.
            let radius = CGFloat(level) * blurStep
            let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: extent)
            return context.createCGImage(blurred, from: extent, format: .RGBA8, colorSpace: space)
        }
    }
}

#if DEBUG
/// `-SongbirdDebugDumpLyricBlur`: writes each row snapshot and its blurred copies as PNGs to tmp/LyricBlur, to inspect
/// the copies the renderer blends.
enum LyricsBlurDump {
    private static let isEnabled = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugDumpLyricBlur")
    /// `-SongbirdDebugBlurTrace`: each blurred row's level and copy state, every frame.
    static let tracesBlur = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugBlurTrace")
    nonisolated(unsafe) private static var count = 0
    private static let lock = NSLock()

    static func write(_ source: CGImage, _ copies: [CGImage]) {
        guard isEnabled else { return }
        let index = lock.withLock {
            count += 1
            return count
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "LyricBlur", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, image) in [("source", source)] + copies.enumerated().map { ("blur\($0.offset + 1)", $0.element) } {
            let url = folder.appending(path: String(format: "%03d-%@.png", index, name))
            guard
                let destination = CGImageDestinationCreateWithURL(
                    url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { continue }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
    }
}
#endif
