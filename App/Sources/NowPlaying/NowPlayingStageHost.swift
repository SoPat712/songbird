#if canImport(UIKit)
import SwiftUI
import UIKit

/// The two parts of the cover that SwiftUI draws itself while a finger or a spring moves it: its corners, which a
/// scaled layer would shrink with it, and its turn to the liner notes.
@MainActor
@Observable
final class NowPlayingStageLook {
    /// In the cover's own layout, `NowPlayingStageGeometry.coverSide` wide.
    var coverRadius: CGFloat = 16
    /// Degrees; every half turn swaps the picture and the notes.
    var turn = 0.0
    /// How dark the picture's lower part is for the buttons on it.
    var scrim = 1.0
    /// The page's pieces are on their way to another size, or under a finger.
    var isMoving = false
    /// The playing position's bar and times, in `coverSpace`: a drag there scrubs.
    @ObservationIgnored var scrubberFrame = CGRect.null
    /// The height the lyrics' own buttons take now; touches above it are the lyrics'.
    @ObservationIgnored var paneButtonsHeight: CGFloat = 0
    /// The whole of the cover's controls, in the cover's own layout.
    nonisolated static let coverSpace = "stage cover controls"
}

/// Keeps what lies over the stage without being one of its pieces out of sight while they move under it.
struct NowPlayingStageHidesWhileMoving: ViewModifier {
    let look: NowPlayingStageLook

    func body(content: Content) -> some View {
        content
            .opacity(look.isMoving ? 0 : 1)
            .allowsHitTesting(!look.isMoving)
            .animation(.easeOut(duration: look.isMoving ? 0.12 : 0.25), value: look.isMoving)
    }
}

struct NowPlayingStageState: Equatable {
    var geometry: NowPlayingStageGeometry
    var size: NowPlayingStageSize
    var showsQueue: Bool
    var showsCoverControls: Bool
    /// The controls at the bottom of the full size.
    var showsBar: Bool
    var barHeight: CGFloat
    var isTurned: Bool
    /// False for a song without lyrics: there is nothing to pull out from beside the cover.
    var canPull: Bool
    var reduceMotion: Bool
}

@MainActor
struct NowPlayingStageActions {
    var onSize: (NowPlayingStageSize) -> Void = { _ in }
    var onTurn: (Bool) -> Void = { _ in }
    /// Where the visible buttons are, in the window.
    var onControlsFrame: (CGRect) -> Void = { _ in }
}

/// Hosts the player's pieces at fixed sizes and moves only their layers, so nothing is laid out while they travel.
@MainActor
struct NowPlayingStageHost<
    Cover: View, CoverControls: View, Name: View, Buttons: View, LyricsPane: View, QueuePane: View,
    PaneButtons: View, Bar: View
>: UIViewControllerRepresentable {
    let state: NowPlayingStageState
    let look: NowPlayingStageLook
    let actions: NowPlayingStageActions
    let cover: Cover
    let coverControls: CoverControls
    let name: Name
    let buttons: Buttons
    let lyrics: LyricsPane
    let queue: QueuePane
    let paneButtons: PaneButtons
    let bar: Bar

    func makeUIViewController(context: Context) -> NowPlayingStageController {
        NowPlayingStageController(look: look)
    }

    func updateUIViewController(_ controller: NowPlayingStageController, context: Context) {
        let environment = context.environment
        controller.actions = actions
        controller.cover.rootView = hosted(cover, environment)
        controller.coverControls.rootView = hosted(coverControls, environment)
        controller.nameBelow.rootView = hosted(name, environment)
        controller.nameBeside.rootView = hosted(name, environment)
        controller.buttons.rootView = hosted(buttons, environment)
        controller.lyrics.rootView = hosted(lyrics, environment)
        controller.queue.rootView = hosted(queue, environment)
        controller.paneButtons.rootView = hosted(paneButtons, environment)
        controller.bar.rootView = hosted(bar, environment)
        controller.update(state)
    }

    private func hosted(_ content: some View, _ environment: EnvironmentValues) -> AnyView {
        // Hosting controllers start a new tree; forward the inherited objects and values together.
        AnyView(content.environment(\.self, environment))
    }
}

@MainActor
final class NowPlayingStageController: UIViewController, UIGestureRecognizerDelegate {
    private enum Drag {
        /// The lyrics or Up next, from where they were caught.
        case pull(NowPlayingStagePlacement)
        case turn(Double)
    }

    let cover = NowPlayingStageController.host()
    let coverControls = NowPlayingStageController.host()
    let nameBelow = NowPlayingStageController.host()
    let nameBeside = NowPlayingStageController.host()
    let buttons = NowPlayingStageController.host()
    let lyrics = NowPlayingStageController.host()
    let queue = NowPlayingStageController.host()
    let paneButtons = NowPlayingStageController.host()
    let bar = NowPlayingStageController.host()
    var actions = NowPlayingStageActions()

    private let look: NowPlayingStageLook
    private var state: NowPlayingStageState?
    private var placement: NowPlayingStagePlacement?
    private var drag: Drag?
    private var turnID = UUID()
    /// The latest motion to a rest; only its end tidies up.
    private var motionID = UUID()
    /// Something came while a finger had the pieces, and has to be caught up with when it lets go.
    private var hasMissedUpdate = false

    // SwiftUI owns each hosting view's layer, so the stage moves a plain view around it instead.
    private let coverSurface = UIView()
    private let nameBelowSurface = UIView()
    private let nameBesideSurface = UIView()
    private let buttonsSurface = UIView()
    private let paneWindow = NowPlayingPassthroughView()
    private let paneMask = NowPlayingPaneMask()
    private let lyricsSurface = UIView()
    private let queueSurface = UIView()
    private let barSurface = UIView()
    private let paneButtonsSurface = NowPlayingPassthroughView()
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))

    private static let spring: TimeInterval = 0.5
    /// For the pieces that go first when the cover and the lyrics trade places.
    private static let leadingSpring: TimeInterval = 0.36
    private static let buttonsSize = CGSize(width: NowPlayingStageGeometry.actionsWidth, height: 44)

    private static func host() -> UIHostingController<AnyView> {
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.autoresizingMask = []
        return host
    }

    init(look: NowPlayingStageLook) {
        self.look = look
        super.init(nibName: nil, bundle: nil)
        view = NowPlayingStageRootView()
        view.backgroundColor = .clear
        paneWindow.mask = paneMask
        view.addSubview(paneWindow)
        // The lyrics' own buttons lie over the bar's shading.
        for surface in [
            nameBelowSurface, nameBesideSurface, buttonsSurface, coverSurface, barSurface, paneButtonsSurface,
        ] {
            view.addSubview(surface)
        }
        paneWindow.addSubview(lyricsSurface)
        paneWindow.addSubview(queueSurface)
        for (host, surface) in [
            (lyrics, lyricsSurface), (queue, queueSurface), (nameBelow, nameBelowSurface),
            (nameBeside, nameBesideSurface), (buttons, buttonsSurface), (cover, coverSurface),
            (coverControls, coverSurface), (bar, barSurface), (paneButtons, paneButtonsSurface),
        ] {
            surface.layer.anchorPoint = .zero
            addChild(host)
            surface.addSubview(host.view)
            host.didMove(toParent: self)
        }
        paneButtonsSurface.takesTouch = { [look] point in
            point.y >= NowPlayingStagePaneButtons.height - look.paneButtonsHeight
        }
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: State

    func update(_ new: NowPlayingStageState) {
        guard let old = state else {
            state = new
            look.turn = new.isTurned ? 180 : 0
            layOut(new, growingOnly: false)
            place(rest(new), cornerSpring: nil)
            fadeNames(rest(new))
            applyFades(new)
            refreshInteraction()
            return
        }
        guard old != new else { return }
        state = new
        if old.isTurned != new.isTurned, drag == nil {
            turnCover(from: new.isTurned ? 0 : 180, by: new.isTurned ? 180 : -180)
        }
        // The finger has the pieces; letting go settles them where the new state wants them.
        guard drag == nil else {
            hasMissedUpdate = true
            return
        }
        let resized = old.geometry != new.geometry
        let rotates = old.geometry.isSideways != new.geometry.isSideways
        let moves = old.size != new.size || rotates || old.showsBar != new.showsBar
        if old.size != new.size || rotates { setMoving(true) }
        layOut(new, growingOnly: moves && !rotates, isMoving: moves)
        if moves {
            settle()
        } else if resized || old.barHeight != new.barHeight {
            UIView.performWithoutAnimation {
                place(rest(new), cornerSpring: nil)
                fadeNames(rest(new))
            }
        }
        if old.showsQueue != new.showsQueue || old.showsCoverControls != new.showsCoverControls
            || old.isTurned != new.isTurned
        {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.applyFades(new)
            }
        }
        refreshInteraction()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if paneWindow.frame != view.bounds { paneWindow.frame = view.bounds }
    }

    #if DEBUG
    private var debugTask: Task<Void, Never>?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard debugTask == nil, ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStageDrags") else { return }
        debugTask = Task { [weak self] in await self?.debugPlay() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        debugTask?.cancel()
        debugTask = nil
    }
    #endif

    // MARK: Placing

    private func rest(_ state: NowPlayingStageState) -> NowPlayingStagePlacement {
        state.geometry.placement(state.size, barHeight: state.showsBar ? state.barHeight : nil)
    }

    private func barFrame(_ state: NowPlayingStageState) -> CGRect { state.geometry.barFrame(height: state.barHeight) }

    private func queueSize(_ state: NowPlayingStageState) -> CGSize {
        state.geometry.queueLayout(state.size, barHeight: state.showsBar ? state.barHeight : nil)
    }

    /// Gives each hosted piece its size for the state. A pane that gets smaller keeps its old size until the motion
    /// is over, so its last rows don't vanish while they are still in sight.
    private func layOut(_ state: NowPlayingStageState, growingOnly: Bool, isMoving: Bool = false) {
        let placement = rest(state)
        UIView.performWithoutAnimation {
            size(
                coverSurface, [cover, coverControls],
                CGSize(
                    width: NowPlayingStageGeometry.coverSide, height: NowPlayingStageGeometry.coverSide))
            for (host, surface, place) in [
                (nameBelow, nameBelowSurface, placement.nameBelow),
                (nameBeside, nameBesideSurface, placement.nameBeside),
            ] {
                // The one that is leaving keeps its line as it was until it is out of sight.
                if isMoving, place.opacity == 0 { continue }
                size(
                    surface, [host],
                    CGSize(
                        width: max(1, (place.frame.width - NowPlayingStageGeometry.actionsWidth + 4) / place.scale),
                        height: state.geometry.nameHeight))
            }
            size(buttonsSurface, [buttons], Self.buttonsSize)
            size(lyricsSurface, [lyrics], state.geometry.lyricsLayout)
            var queueSize = queueSize(state)
            if growingOnly, queueSize.width == queueSurface.bounds.width {
                queueSize.height = max(queueSize.height, queueSurface.bounds.height)
            }
            size(queueSurface, [queue], queueSize)
            size(barSurface, [bar], barFrame(state).size)
            size(
                paneButtonsSurface, [paneButtons],
                CGSize(width: NowPlayingStagePaneButtons.width, height: NowPlayingStagePaneButtons.height))
        }
    }

    private func size(_ surface: UIView, _ hosts: [UIHostingController<AnyView>], _ size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        guard surface.bounds != bounds || hosts.contains(where: { $0.view.frame != bounds }) else { return }
        surface.bounds = bounds
        for host in hosts { host.view.frame = bounds }
    }

    private func place(_ placement: NowPlayingStagePlacement, cornerSpring: TimeInterval?) {
        self.placement = placement
        placeCover(placement, cornerSpring: cornerSpring)
        placeRest(placement)
    }

    /// The cover and the name that follows its edge.
    private func placeCover(_ placement: NowPlayingStagePlacement, cornerSpring: TimeInterval?) {
        guard let state else { return }
        let coverScale = placement.cover.width / NowPlayingStageGeometry.coverSide
        move(coverSurface, to: placement.cover.origin, scale: coverScale)
        let controls = state.showsCoverControls ? placement.coverControls : 0
        coverControls.view.alpha = controls
        place(nameBesideSurface, placement.nameBeside)

        // Either one draws the whole cover again. Under a finger the corner only scales with the cover, and the shade
        // behind the controls follows in a few steps; letting go sets both.
        let isHeld = drag != nil && cornerSpring == nil
        let radius = isHeld ? look.coverRadius : placement.coverRadius / max(0.01, coverScale)
        let scrim = isHeld ? (controls * 5).rounded() / 5 : controls
        guard look.coverRadius != radius || look.scrim != scrim else { return }
        withAnimation(cornerSpring.map { .spring(duration: $0, bounce: 0) }) {
            look.coverRadius = radius
            look.scrim = scrim
        }
    }

    private func place(_ surface: UIView, _ name: NowPlayingStageNamePlace) {
        move(surface, to: name.frame.origin, scale: name.scale)
    }

    /// Moves a piece by its layer. Through the view's own center and transform, UIKit told everything inside that it
    /// had moved, and SwiftUI then laid out and drew every row of the lyrics again at each step of a drag.
    private func move(_ surface: UIView, to origin: CGPoint, scale: CGFloat = 1) {
        surface.layer.position = origin
        surface.layer.transform = CATransform3DMakeScale(scale, scale, 1)
    }

    private func placeRest(_ placement: NowPlayingStagePlacement) {
        guard let state else { return }
        place(nameBelowSurface, placement.nameBelow)
        // The last glyph lines up with the margin, not its touch area.
        move(
            buttonsSurface,
            to: CGPoint(
                x: placement.name.maxX - Self.buttonsSize.width + 9,
                y: placement.name.midY - Self.buttonsSize.height / 2))
        let visible = placement.pane.insetBy(dx: -NowPlayingStageGeometry.lyricsLeading, dy: 0)
        paneMask.place(visible)
        paneWindow.touchArea = visible
        move(
            lyricsSurface,
            to: CGPoint(
                x: placement.pane.minX - NowPlayingStageGeometry.lyricsLeading * placement.lyricsScale,
                y: placement.pane.minY),
            scale: placement.lyricsScale)
        move(
            queueSurface,
            to: CGPoint(x: placement.pane.minX - NowPlayingStageGeometry.queueMargin, y: placement.pane.minY))
        paneWindow.alpha = placement.paneOpacity
        // At the lyrics' lower edge, or the Home indicator's where they run on under it.
        let buttonsBottom = min(placement.pane.maxY, state.geometry.size.height - state.geometry.bottomInset) - 12
        move(
            paneButtonsSurface,
            to: CGPoint(x: placement.pane.minX - 8, y: buttonsBottom - NowPlayingStagePaneButtons.height))
        paneButtonsSurface.alpha = state.showsQueue ? 0 : placement.paneOpacity
        let barFrame = barFrame(state)
        let barIsUp = state.showsBar && state.size == .full
        move(barSurface, to: CGPoint(x: barFrame.minX, y: barFrame.minY + (barIsUp ? 0 : 36)))
        barSurface.alpha = barIsUp ? 1 : 0
    }

    private func applyFades(_ state: NowPlayingStageState) {
        lyricsSurface.alpha = state.showsQueue ? 0 : 1
        queueSurface.alpha = state.showsQueue ? 1 : 0
        paneButtonsSurface.alpha = state.showsQueue ? 0 : placement?.paneOpacity ?? 1
        let controls = state.showsCoverControls ? placement?.coverControls ?? 1 : 0
        coverControls.view.alpha = controls
        if look.scrim != controls { withAnimation(.easeOut(duration: 0.25)) { look.scrim = controls } }
    }

    private func fadeNames(_ placement: NowPlayingStagePlacement) {
        nameBelowSurface.alpha = placement.nameBelow.opacity
        nameBesideSurface.alpha = placement.nameBeside.opacity
    }

    /// The same fades in the spring's own time: the name under the cover shows only while the cover is large.
    private func swapNames(_ placement: NowPlayingStagePlacement) {
        let options: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]
        let growsBelow = placement.nameBelow.opacity > 0
        UIView.animate(
            withDuration: growsBelow ? 0.18 : 0.09, delay: growsBelow ? 0.2 : 0, options: options
        ) {
            self.nameBelowSurface.alpha = placement.nameBelow.opacity
        }
        UIView.animate(
            withDuration: growsBelow ? 0.18 : 0.24, delay: growsBelow ? 0 : 0.08, options: options
        ) {
            self.nameBesideSurface.alpha = placement.nameBeside.opacity
        }
    }

    private func settle(velocity: CGFloat = 0) {
        guard let state else { return }
        let target = rest(state)
        let id = UUID()
        motionID = id
        let finish = { [weak self] in
            guard let self, let state = self.state, motionID == id else { return }
            guard drag == nil else {
                hasMissedUpdate = true
                return
            }
            setMoving(false)
            layOut(state, growingOnly: false)
            reportControls()
        }
        guard !state.reduceMotion else {
            UIView.transition(with: view, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                UIView.performWithoutAnimation {
                    self.place(target, cornerSpring: nil)
                    self.fadeNames(target)
                }
            } completion: { _ in
                finish()
            }
            return
        }
        swapNames(target)
        let change = placement?.coverChange(to: target) ?? .stays
        placement = target
        let coverSpring = change == .shrinks ? Self.leadingSpring : Self.spring
        let restSpring = change == .grows ? Self.leadingSpring : Self.spring
        let coverIsLast = coverSpring > restSpring
        let options: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]
        UIView.animate(
            springDuration: coverSpring, bounce: 0, initialSpringVelocity: velocity, delay: 0, options: options
        ) {
            self.placeCover(target, cornerSpring: coverSpring)
        } completion: { _ in
            if coverIsLast { finish() }
        }
        UIView.animate(
            springDuration: restSpring, bounce: 0, initialSpringVelocity: velocity, delay: 0, options: options
        ) {
            self.placeRest(target)
        } completion: { _ in
            if !coverIsLast { finish() }
        }
    }

    private func setMoving(_ isMoving: Bool) {
        if look.isMoving != isMoving { look.isMoving = isMoving }
    }

    /// Pieces out of sight take no touches and aren't read out.
    private func refreshInteraction() {
        guard let state else { return }
        let paneIsUp = state.size != .cover
        for (host, isActive) in [
            (lyrics, paneIsUp && !state.showsQueue), (queue, paneIsUp && state.showsQueue),
            (coverControls, state.size != .full && state.showsCoverControls && !state.isTurned),
            (nameBelow, rest(state).nameBelow.opacity > 0), (nameBeside, rest(state).nameBeside.opacity > 0),
            (bar, state.size == .full && state.showsBar), (paneButtons, paneIsUp && !state.showsQueue),
        ] {
            host.view.isUserInteractionEnabled = isActive
            host.view.accessibilityElementsHidden = !isActive
        }
        reportControls()
    }

    private func reportControls() {
        guard let state, view.window != nil else { return }
        if state.size == .full {
            actions.onControlsFrame(state.showsBar ? view.convert(barFrame(state), to: nil) : .zero)
        } else if state.showsCoverControls, !state.isTurned {
            let cover = rest(state).cover
            actions.onControlsFrame(
                view.convert(
                    CGRect(x: cover.minX, y: cover.midY, width: cover.width, height: cover.height / 2), to: nil))
        } else {
            actions.onControlsFrame(.zero)
        }
    }

    // MARK: Turning the cover

    /// Turns the cover to its other side, from a rest or from under the finger, and leaves it at the angle that side
    /// rests at.
    private func turnCover(from start: Double, by degrees: Double) {
        guard let state else { return }
        let id = UUID()
        turnID = id
        let rest = state.isTurned ? 180.0 : 0
        guard !state.reduceMotion else {
            withAnimation(.easeOut(duration: 0.2)) { look.turn = rest }
            return
        }
        withAnimation(.spring(duration: 0.5, bounce: 0.12), completionCriteria: .removed) {
            look.turn = start + degrees
        } completion: { [weak self] in
            guard let self, turnID == id, drag == nil else { return }
            look.turn = rest
        }
    }

    // MARK: Dragging

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === pan, state != nil else { return true }
        let translation = pan.translation(in: view)
        let location = pan.location(in: view)
        let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
        let velocity = pan.velocity(in: view)
        guard NowPlayingStageDrag.begins(velocity: velocity, startX: view.convert(start, to: nil).x)
        else { return false }
        return dragKind(at: start, toTheRight: velocity.x > 0) != nil
    }

    /// A ruler that scrolls sideways, as the one for the lyrics' timing, keeps its drags.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard recognizer === pan else { return true }
        var touched = touch.view
        while let current = touched, current !== view {
            if let scroll = current as? UIScrollView, scroll.isScrollEnabled,
                scroll.contentSize.width > scroll.bounds.width + 1
            {
                return false
            }
            touched = current.superview
        }
        return true
    }

    private enum Zone { case pull, turn }

    private func dragKind(at point: CGPoint, toTheRight: Bool) -> Zone? {
        guard let state else { return nil }
        let placement = rest(state)
        if state.size == .full, state.showsBar, barFrame(state).contains(point) { return nil }
        // A swipe on the name changes songs.
        if placement.name.insetBy(dx: 0, dy: -6).contains(point) { return nil }
        if placement.cover.contains(point) {
            if state.size == .full { return .pull }
            if state.showsCoverControls, !state.isTurned {
                let inControls = view.convert(point, to: coverControls.view)
                if look.scrubberFrame.insetBy(dx: -8, dy: -14).contains(inControls) { return nil }
            }
            return .turn
        }
        // Up next's rows have swipes of their own. Where a row has none that way the drag is a pull: left to the
        // row, letting go of it counted as a tap and played the song.
        if state.showsQueue, state.size != .cover, let list = queueList(at: point),
            list.takesDrag?(view.convert(point, to: list), toTheRight) == true
        {
            return nil
        }
        return .pull
    }

    private func queueList(at point: CGPoint) -> QueueNativeCollectionView? {
        var touched = view.hitTest(point, with: nil)
        while let current = touched, current !== view {
            if let list = current as? QueueNativeCollectionView { return list }
            touched = current.superview
        }
        return nil
    }

    @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: view)
        switch recognizer.state {
        case .began:
            let location = recognizer.location(in: view)
            beginDrag(
                dragKind(
                    at: CGPoint(x: location.x - translation.x, y: location.y - translation.y),
                    toTheRight: translation.x > 0) ?? .pull)
            moveDrag(translation.x)
        case .changed:
            moveDrag(translation.x)
        case .ended:
            endDrag(translation.x, velocity: recognizer.velocity(in: view).x)
        case .cancelled, .failed:
            endDrag(0, velocity: 0)
        default:
            break
        }
    }

    private func beginDrag(_ zone: Zone) {
        guard let state else { return }
        switch zone {
        case .turn:
            turnID = UUID()
            drag = .turn(state.isTurned ? 180 : 0)
        case .pull:
            // Taken over where the pieces are on screen, also in the middle of a spring.
            let caught = placementOnScreen() ?? rest(state)
            // The spring's own end has nothing left to do: letting go starts another.
            motionID = UUID()
            for surface in [
                coverSurface, nameBelowSurface, nameBesideSurface, buttonsSurface, paneWindow, lyricsSurface,
                queueSurface, barSurface, coverControls.view,
            ] { surface?.layer.removeAllAnimations() }
            paneMask.stop()
            drag = .pull(caught)
            setMoving(true)
            // The rows a larger pane uncovers have to be there before the finger gets to them.
            let full = state.geometry.queueLayout(.full)
            if state.showsQueue, queueSurface.bounds.width == full.width {
                UIView.performWithoutAnimation { size(queueSurface, [queue], full) }
            }
            place(caught, cornerSpring: nil)
            fadeNames(caught)
        }
    }

    private func moveDrag(_ translation: CGFloat) {
        guard let state, let drag, !state.reduceMotion else { return }
        switch drag {
        case .turn(let rest):
            look.turn = rest + NowPlayingStageDrag.turn(translation)
        case .pull(let caught):
            var heading = NowPlayingStageDrag.heading(from: state.size, translation: translation)
            if !state.canPull { heading = state.size }
            guard heading != state.size else {
                // Nothing further that way: the pane gives a little and comes back.
                var held = caught
                if state.size != .cover { held.pane.origin.x += translation * 0.15 }
                place(held, cornerSpring: nil)
                fadeNames(held)
                return
            }
            let pulled = caught.mixed(
                with: state.geometry.placement(heading), by: abs(translation) / state.geometry.travel)
            place(pulled, cornerSpring: nil)
            fadeNames(pulled)
        }
    }

    private func endDrag(_ translation: CGFloat, velocity: CGFloat) {
        guard let drag, var new = state else { return }
        self.drag = nil
        let catchesUp = hasMissedUpdate
        hasMissedUpdate = false
        switch drag {
        case .turn(let start):
            // The page can have changed under the finger: lyrics that fill it leave the cover no notes to turn to.
            let turns =
                new.size != .full && NowPlayingStageDrag.turnsCover(after: translation, velocity: velocity)
            if turns {
                new.isTurned = start == 0
                state = new
                turnCover(from: start, by: translation < 0 ? -180 : 180)
                applyFades(new)
            } else {
                restCover(new)
            }
            if catchesUp {
                layOut(new, growingOnly: false)
                settle()
            }
            refreshInteraction()
            if turns { actions.onTurn(new.isTurned) }
        case .pull:
            let size =
                new.canPull
                ? NowPlayingStageDrag.size(after: translation, velocity: velocity, from: new.size) : new.size
            let changed = size != new.size
            new.size = size
            state = new
            layOut(new, growingOnly: !catchesUp, isMoving: !catchesUp)
            settle(velocity: min(12, abs(velocity) / new.geometry.travel))
            if catchesUp { restCover(new) }
            refreshInteraction()
            if changed {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                actions.onSize(size)
            }
        }
    }

    /// Lets go of the cover where the state wants it, with the buttons and the pane that belong to it.
    private func restCover(_ state: NowPlayingStageState) {
        turnID = UUID()
        withAnimation(.spring(duration: 0.4, bounce: 0.15)) { look.turn = state.isTurned ? 180 : 0 }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.applyFades(state)
        }
    }

    /// The placement as the layers show it now, which in the middle of a spring isn't the one they are heading for.
    private func placementOnScreen() -> NowPlayingStagePlacement? {
        guard var shown = placement, let coverLayer = coverSurface.layer.presentation(),
            let belowLayer = nameBelowSurface.layer.presentation(),
            let besideLayer = nameBesideSurface.layer.presentation(),
            let lyricsLayer = lyricsSurface.layer.presentation(),
            let buttonsLayer = buttonsSurface.layer.presentation(),
            let maskFrame = paneMask.frameOnScreen
        else { return placement }
        let side = NowPlayingStageGeometry.coverSide * coverLayer.transform.m11
        shown.cover = CGRect(origin: coverLayer.position, size: CGSize(width: side, height: side))
        func caught(_ place: NowPlayingStageNamePlace, _ layer: CALayer) -> NowPlayingStageNamePlace {
            NowPlayingStageNamePlace(
                frame: CGRect(origin: layer.position, size: place.frame.size), scale: layer.transform.m11,
                opacity: CGFloat(layer.opacity))
        }
        // The row's place is where its buttons are, the other way round from `placeRest`.
        shown.name.origin = CGPoint(
            x: buttonsLayer.position.x + Self.buttonsSize.width - 9 - shown.name.width,
            y: buttonsLayer.position.y + (Self.buttonsSize.height - shown.name.height) / 2)
        shown.nameBelow = caught(shown.nameBelow, belowLayer)
        shown.nameBeside = caught(shown.nameBeside, besideLayer)
        shown.lyricsScale = lyricsLayer.transform.m11
        shown.pane = maskFrame.insetBy(dx: NowPlayingStageGeometry.lyricsLeading, dy: 0)
        shown.paneOpacity = CGFloat(paneWindow.layer.presentation()?.opacity ?? Float(shown.paneOpacity))
        return shown
    }

    #if DEBUG
    /// `-SongbirdDebugStageDrags`: pulls, turns and lets go as a finger would, to film the motion on a simulator.
    func debugPlay() async {
        func drag(
            _ zone: Zone, to end: CGFloat, frames: Int = 34, velocity: CGFloat = 0, midway: () -> Void = {}
        ) async throws {
            beginDrag(zone)
            for frame in 1...frames {
                if frame == frames / 2 { midway() }
                moveDrag(end * (1 - pow(1 - CGFloat(frame) / CGFloat(frames), 2)))
                try await Task.sleep(for: .milliseconds(16))
            }
            endDrag(end, velocity: velocity)
            try await Task.sleep(for: .milliseconds(1100))
        }
        do {
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(1500))
                guard let size = state?.size else { continue }
                if size == .half { try await drag(.turn, to: 150) }
                if state?.isTurned == true { try await drag(.turn, to: 150) }
                try await drag(.pull, to: -60)
                try await drag(.pull, to: -170)
                try await drag(.pull, to: 170)
                try await drag(.pull, to: 170)
                try await drag(.pull, to: -170)
                // The page changes while the cover is held, as when a song without lyrics comes on.
                try await drag(.turn, to: 40, midway: { self.actions.onSize(.cover) })
                actions.onSize(.half)
            }
        } catch {}
    }
    #endif
}

/// Shows the pane down to its lower edge, where the lyrics or rows fade out. Its two parts are views, so UIKit's
/// springs move them with everything else.
@MainActor
private final class NowPlayingPaneMask: UIView {
    private let solid = UIView()
    private let fade = NowPlayingFadeView()

    init() {
        super.init(frame: .zero)
        solid.backgroundColor = .black
        addSubview(solid)
        addSubview(fade)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func place(_ rect: CGRect) {
        let fadeHeight = min(NowPlayingStageGeometry.paneFade, rect.height / 3)
        // Room above for the glow of a first line.
        solid.frame = CGRect(
            x: rect.minX, y: rect.minY - 6, width: rect.width, height: max(0, rect.height - fadeHeight + 6))
        fade.frame = CGRect(x: rect.minX, y: rect.maxY - fadeHeight, width: rect.width, height: fadeHeight)
    }

    var frameOnScreen: CGRect? {
        guard let top = solid.layer.presentation()?.frame, let bottom = fade.layer.presentation()?.frame else {
            return nil
        }
        return CGRect(x: top.minX, y: top.minY + 6, width: top.width, height: bottom.maxY - top.minY - 6)
    }

    func stop() {
        solid.layer.removeAllAnimations()
        fade.layer.removeAllAnimations()
    }
}

@MainActor
private final class NowPlayingFadeView: UIView {
    override static var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        (layer as? CAGradientLayer)?.colors = [UIColor.black.cgColor, UIColor.clear.cgColor]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// Holds pieces without taking touches itself, nor where its mask hides them: the lyrics run on under the controls
/// and beside them, where a touch would jump to a line that can't be seen.
@MainActor
private class NowPlayingPassthroughView: UIView {
    var touchArea = CGRect.infinite
    var takesTouch: (CGPoint) -> Bool = { _ in true }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard touchArea.contains(point), takesTouch(point) else { return nil }
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// The stage itself takes touches on its empty parts, where a pull can start as well.
@MainActor
private final class NowPlayingStageRootView: UIView {}
#endif
