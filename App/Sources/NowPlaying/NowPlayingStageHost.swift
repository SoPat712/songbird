#if canImport(UIKit)
import DesignSystem
import Player
import ServerKit
import SwiftUI
import UIKit

/// What SwiftUI draws itself while a finger or a spring moves the pieces: the cover's corners, which a scaled layer
/// would shrink with it, its turn to the liner notes, and the controls' two shapes.
@MainActor
@Observable
final class NowPlayingStageLook {
    /// In the cover's own layout, `NowPlayingStageGeometry.coverSide` wide.
    var coverRadius: CGFloat = 16
    /// Degrees; every half turn swaps the picture and the notes.
    var turn = 0.0
    /// How far the picture's lower part dissolves for the controls on it.
    var shade = 0.0
    /// The playing position between the buttons rather than over them.
    var controlsAreOneLine = false
    /// Where the controls are in the bar of an iPad on its side; nil on every other page.
    var barPlan: NowPlayingStageBarPlan?
    /// The page's pieces are on their way to another size, or under a finger.
    var isMoving = false
    /// The liner notes are made when a finger first lands on the cover, or as it turns by itself. As part of every
    /// opening they slowed it down, needed or not, and made a moment after it they stopped the lyrics on their way.
    var notesAreWanted = false
    /// The way the phone lies now. An action can run from a copy of the player's view made before the phone turned,
    /// whose environment still says the other way.
    @ObservationIgnored var isSideways = false
    /// The buttons beside the lyrics are faint. No view reads it: waking them must cost a touch nothing.
    @ObservationIgnored var controlsAreDim = false {
        didSet { if oldValue != controlsAreDim { onDim?(controlsAreDim) } }
    }
    @ObservationIgnored fileprivate var onDim: ((Bool) -> Void)?
    /// Buttons that sit on the cover have left it, and all of the picture shows. A tap on the cover changes it.
    @ObservationIgnored var coverIsClear = false {
        didSet { if oldValue != coverIsClear { onClear?() } }
    }
    @ObservationIgnored fileprivate var onClear: (() -> Void)?
    /// The angle the cover shows, also in the middle of a turn.
    @ObservationIgnored let turnProbe = CoverTurnProbe()
    /// The playing position's bar and times, in `controlsSpace`: a drag there scrubs.
    @ObservationIgnored var scrubberFrame = CGRect.null
    nonisolated static let controlsSpace = "stage controls"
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
    var isTurned: Bool
    var reduceMotion: Bool
    /// The listener is arranging the page: it is smaller, and only the line and the words' size answer to a finger.
    var isArranging = false
    /// Upright, the bar with the buttons was put away.
    var barIsAway = false
    /// The pane has lyrics or rows that scroll and fade out at its lower edge. What stands there for a song without
    /// lyrics does neither: it ends in full above the edge, and a pull that begins on it moves the page.
    var paneScrolls = true
    /// The color of the frame around the smaller page, and of the bar's tint and handle.
    var frameColor = Color.white
}

extension NowPlayingStageState {
    /// Only a phone on its side can be arranged; as it turns upright, `isArranging` is a step behind.
    var isArranged: Bool { isArranging && geometry.isSideways }
}

@MainActor
struct NowPlayingStageActions {
    var onSize: (NowPlayingStageSize) -> Void = { _ in }
    var onTurn: (Bool) -> Void = { _ in }
    /// The line beside the cover was let go with the cover this large a share of the tallest one.
    var onCoverShare: (CGFloat) -> Void = { _ in }
    /// A pinch asks for words this size.
    var onLyricsSize: (CGFloat) -> Void = { _ in }
    var onHold: () -> Void = {}
    /// A tap on the page while it is arranged.
    var onArranged: () -> Void = {}
    /// A swipe down put the bar away.
    var onBarAway: () -> Void = {}
    /// A sideways drag on the name, or on the small cover beside it.
    var onSong: (NowPlayingSongDrag) -> Void = { _ in }
    /// A slanted pull has begun to show the page behind the player, or has let it be hidden again.
    var onSlantedPull: (Bool) -> Void = { _ in }
    /// It was let go far enough down.
    var onClose: () -> Void = {}
    /// Where the buttons are, in the window.
    var onControlsFrame: (CGRect) -> Void = { _ in }
}

/// A piece of the stage and all that it shows. It is handed on only when that has changed: the page's own view is
/// made again several times while the phone turns, or lyrics and Up next change places, mostly for reasons that don't
/// concern the pieces.
struct NowPlayingStagePiece<Key: Equatable, Content: View>: View, Equatable {
    /// SwiftUI compares views on the main thread, and so does the stage.
    nonisolated(unsafe) let key: Key
    @ViewBuilder let content: @MainActor () -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }

    var body: some View { content() }
}

/// What the pieces read from around them, for telling whether it has changed: `EnvironmentValues` can't be compared.
/// The way the phone lies isn't among it, since only the lyrics ask for it. They have it in their own key.
struct NowPlayingStageSurroundings: Equatable {
    private let dynamicTypeSize: DynamicTypeSize
    private let colorScheme: ColorScheme
    private let contrast: ColorSchemeContrast
    private let legibilityWeight: LegibilityWeight?
    private let layoutDirection: LayoutDirection
    private let displayScale: CGFloat
    private let locale: Locale
    private let isEnabled: Bool
    private let scenePhase: ScenePhase
    private let accessibility: [Bool]
    private let suppressesAnnouncements: Bool
    private let playerIsWide: Bool
    private let lyricsPalette: ArtworkPalette?
    private let objects: [ObjectIdentifier?]

    init(_ values: EnvironmentValues) {
        dynamicTypeSize = values.dynamicTypeSize
        colorScheme = values.colorScheme
        contrast = values.colorSchemeContrast
        legibilityWeight = values.legibilityWeight
        layoutDirection = values.layoutDirection
        displayScale = values.displayScale
        locale = values.locale
        isEnabled = values.isEnabled
        scenePhase = values.scenePhase
        accessibility = [
            // Whether anything reads the screen: pieces that kept the value from before stayed empty for it.
            values.accessibilityEnabled,
            values.accessibilityReduceMotion, values.accessibilityReduceTransparency,
            values.accessibilityVoiceOverEnabled, values.accessibilitySwitchControlEnabled,
            values.accessibilityDifferentiateWithoutColor, values.accessibilityShowButtonShapes,
        ]
        suppressesAnnouncements = values.lyricsAnnouncementsAreSuppressed
        playerIsWide = values.playerIsWide
        lyricsPalette = values.lyricsArtworkPalette
        objects = [
            values[PlayerController.self].map(ObjectIdentifier.init),
            values[AccountManager.self].map(ObjectIdentifier.init),
            values[ItemFactsStore.self].map(ObjectIdentifier.init),
            values.lyricsKaraokeControls.map(ObjectIdentifier.init),
        ]
    }
}

/// Hosts the player's pieces at fixed sizes and moves only their layers, so nothing is laid out while they travel.
@MainActor
struct NowPlayingStageHost<
    Cover: View & Equatable, Name: View & Equatable, Buttons: View & Equatable, LyricsPane: View & Equatable,
    QueuePane: View & Equatable, FollowButton: View & Equatable, Controls: View & Equatable,
    SmallButtons: View & Equatable
>: UIViewControllerRepresentable {
    /// The entry that plays.
    let song: UUID?
    let state: NowPlayingStageState
    let look: NowPlayingStageLook
    let actions: NowPlayingStageActions
    let cover: Cover
    let name: Name
    let buttons: Buttons
    let lyrics: LyricsPane
    let queue: QueuePane
    let followButton: FollowButton
    let controls: Controls
    let smallButtons: SmallButtons

    func makeUIViewController(context: Context) -> NowPlayingStageController {
        NowPlayingStageController(look: look)
    }

    func updateUIViewController(_ controller: NowPlayingStageController, context: Context) {
        let environment = context.environment
        controller.actions = actions
        controller.stillness = environment.nowPlayingStillness
        // The lyrics' blurred pictures are drawn with the view's own text size, which a limit set in SwiftUI misses.
        let textSize = UIContentSizeCategory(environment.dynamicTypeSize)
        if controller.traitCollection.preferredContentSizeCategory != textSize {
            controller.traitOverrides.preferredContentSizeCategory = textSize
        }
        let surroundings = NowPlayingStageSurroundings(environment)
        let transaction = context.transaction
        func show(
            _ piece: some View & Equatable, in host: UIHostingController<AnyView>,
            _ turn: NowPlayingStageController.SongTurn = .first
        ) {
            controller.show(piece, in: host, turn, environment, surroundings, transaction)
        }
        controller.follow(song)
        let hidden = controller.hiddenWhileOpening(state)
        show(cover, in: controller.cover)
        show(name, in: controller.nameBelow, hidden === controller.nameBelow ? .lyrics : .first)
        show(name, in: controller.nameBeside, hidden === controller.nameBeside ? .lyrics : .first)
        show(buttons, in: controller.buttons, .buttons)
        show(queue, in: controller.queue)
        show(followButton, in: controller.followButton, .lyrics)
        show(controls, in: controller.controls.host, .buttons)
        show(smallButtons, in: controller.smallButtons.host, .buttons)
        controller.waitingLyrics = { [weak controller, lyrics] in
            guard let controller else { return }
            controller.show(lyrics, in: controller.lyrics, .lyrics, environment, surroundings, transaction)
        }
        controller.update(state)
        controller.showWaitingLyrics()
    }
}

/// A row of buttons, which fades from one place to another.
@MainActor
final class NowPlayingStageRow {
    fileprivate let surface = NowPlayingStageRowView()
    let host = NowPlayingStageController.host()
    /// The place it is laid out for.
    fileprivate var shown: NowPlayingStageRowPlace?
    /// Where it comes back, while it fades out of its old place.
    fileprivate var heading: NowPlayingStageRowPlace?
    /// The latest change of place; an earlier one that is still under way ends there.
    fileprivate var changeID = UUID()
    /// How visible it is, or is about to be, while it follows the line beside the cover.
    fileprivate var followedOpacity: CGFloat?
}

@MainActor
final class NowPlayingStageController: UIViewController, UIGestureRecognizerDelegate {
    private enum Drag {
        /// The lyrics or Up next, from where they were caught, by a finger going up and down or to the sides.
        case pull(NowPlayingStagePlacement, isUpright: Bool)
        /// The cover, from the angle it was caught at.
        case turn(Double)
        /// The line beside the cover, from the cover's width and, where it caught the pieces on their way, from there.
        case divide(CGFloat, caught: NowPlayingStagePlacement?)
        /// The bar, from where it was caught.
        case bar(NowPlayingStagePlacement)
    }

    let cover = NowPlayingStageController.host()
    let nameBelow = NowPlayingStageController.host()
    let nameBeside = NowPlayingStageController.host()
    let buttons = NowPlayingStageController.host()
    let lyrics = NowPlayingStageController.host()
    let queue = NowPlayingStageController.host()
    let followButton = NowPlayingStageController.host()
    let controls = NowPlayingStageRow()
    let smallButtons = NowPlayingStageRow()
    var actions = NowPlayingStageActions()
    /// Told while the pieces move, so nothing out of sight is built under them.
    var stillness: NowPlayingStillness?

    private let look: NowPlayingStageLook
    private var state: NowPlayingStageState?
    private var placement: NowPlayingStagePlacement?
    private var drag: Drag?
    /// The words' size when a pinch began.
    private var pinched: (placement: NowPlayingStagePlacement, size: CGFloat)?
    private var turnID = UUID()
    /// The latest change of how the name in an iPad's bar shows; an earlier one ends there.
    private var nameFadeID = UUID()
    /// The latest motion to a rest; only its end tidies up.
    private var motionID = UUID()
    private var pageMoveID = UUID()
    /// Something came while a finger had the pieces, and has to be caught up with when it lets go.
    private var hasMissedUpdate = false
    private var hiddenPaneTask: Task<Void, Never>?
    /// The lyrics or Up next are fading out to be laid out for the page's other side.
    private var paneTurnID: UUID?
    private var paneTradeID: UUID?

    /// Everything below, moved as one while the listener arranges it.
    private let page = NowPlayingStageRootView()
    private let pageFrame = UIView()
    // SwiftUI owns each hosting view's layer, so the stage moves a plain view around it instead.
    private let coverSurface = UIView()
    private let nameBelowSurface = UIView()
    private let nameBesideSurface = UIView()
    private let buttonsSurface = UIView()
    private let paneWindow = NowPlayingPassthroughView()
    private let paneMask = NowPlayingPaneMask()
    // The panes' own places are their surfaces'; what carries those only moves while the two trade places.
    private let lyricsDepth = NowPlayingPassthroughView()
    private let queueSlide = NowPlayingPassthroughView()
    private let lyricsSurface = UIView()
    private let queueSurface = UIView()
    private let followSurface = NowPlayingPassthroughView()
    private let divider = NowPlayingStageDividerView()
    private let bar = NowPlayingStageBarView()
    private lazy var pan = NowPlayingStagePan(target: self, action: #selector(pan(_:)))
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
    private lazy var hold = UILongPressGestureRecognizer(target: self, action: #selector(hold(_:)))
    private lazy var arrangedTap = UITapGestureRecognizer(target: self, action: #selector(tapArranged))
    private lazy var dividerTap = UITapGestureRecognizer(target: self, action: #selector(tapDivider(_:)))

    private static let spring: TimeInterval = 0.5
    /// For the pieces that go first when the cover and the lyrics trade places.
    private static let leadingSpring: TimeInterval = 0.36
    private static let paneSpring: TimeInterval = 0.42
    private static let buttonsSize = CGSize(width: NowPlayingStageGeometry.actionsWidth, height: 44)

    fileprivate static func host() -> UIHostingController<AnyView> {
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.autoresizingMask = []
        return host
    }

    init(look: NowPlayingStageLook) {
        self.look = look
        super.init(nibName: nil, bundle: nil)
        view = NowPlayingPassthroughView()
        view.backgroundColor = .clear
        page.layer.anchorPoint = .zero
        view.addSubview(page)
        pageFrame.isUserInteractionEnabled = false
        pageFrame.alpha = 0
        pageFrame.layer.cornerRadius = 46
        pageFrame.layer.cornerCurve = .continuous
        pageFrame.layer.borderWidth = 2
        page.addSubview(pageFrame)
        paneWindow.mask = paneMask
        page.addSubview(paneWindow)
        for surface in [
            nameBelowSurface, nameBesideSurface, buttonsSurface, coverSurface, bar, smallButtons.surface,
            controls.surface, followSurface, divider,
        ] {
            page.addSubview(surface)
        }
        for (carrier, surface) in [(lyricsDepth, lyricsSurface), (queueSlide, queueSurface)] {
            paneWindow.addSubview(carrier)
            carrier.addSubview(surface)
        }
        for (host, surface) in [
            (lyrics, lyricsSurface), (queue, queueSurface), (nameBelow, nameBelowSurface),
            (nameBeside, nameBesideSurface), (buttons, buttonsSurface), (cover, coverSurface),
            (smallButtons.host, smallButtons.surface), (controls.host, controls.surface), (followButton, followSurface),
        ] {
            surface.layer.anchorPoint = .zero
            addChild(host)
            surface.addSubview(host.view)
            host.didMove(toParent: self)
        }
        pan.maximumNumberOfTouches = 1
        pan.outranks = { [weak self] view in
            guard let self else { return false }
            return [cover, nameBelow, nameBeside].contains { view.isDescendant(of: $0.view) }
        }
        for recognizer in [pan, pinch, hold, arrangedTap] {
            recognizer.delegate = self
            page.addGestureRecognizer(recognizer)
        }
        divider.addGestureRecognizer(dividerTap)
        divider.onAccessibilityAdjust = { [weak self] grows in self?.adjustCover(grows: grows) }
        look.onDim = { [weak self] in self?.dimControls($0) }
        look.onClear = { [weak self] in self?.showOrClearPicture() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Content

    /// What a piece's host shows. Given a new root view instead, SwiftUI leaves out every transition below it: the
    /// song's name jumped where it should slide.
    @Observable
    final class Content {
        var view = AnyView(EmptyView())
    }

    private struct Root: View {
        let content: Content

        var body: some View { content.view }
    }

    private struct Shown<Piece: Equatable> {
        let piece: Piece
        let surroundings: NowPlayingStageSurroundings
    }

    /// What each piece was last given.
    private var shown: [ObjectIdentifier: Any] = [:]
    private var contents: [ObjectIdentifier: Content] = [:]
    /// What the parts out of sight are still to be given.
    private var unseen: [ObjectIdentifier: () -> Void] = [:]
    private var unseenTask: Task<Void, Never>?

    /// A new song reaches the pieces in turns, some frames apart: all of them at once held the page up for a tenth of
    /// a second, just as the cover began to turn. So does the page that opens, still as small as the bar it grows from.
    enum SongTurn: Int, Comparable {
        case first, buttons, lyrics
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }
    private var song: UUID?
    /// The last turn taken, while a song comes in.
    private var songTurn: SongTurn?
    private var isOpening = false
    private var waitingForTurn: [ObjectIdentifier: (turn: SongTurn, hand: () -> Void)] = [:]
    private var songTask: Task<Void, Never>?

    fileprivate func follow(_ song: UUID?) {
        guard song != self.song else { return }
        let isFirst = self.song == nil
        self.song = song
        // `-SongbirdDebugSkip songTurns,openTurns` hands everything on at once, for comparing.
        guard song != nil, isStill, !NowPlayingDebugSkip.skips(isFirst ? "openTurns" : "songTurns") else { return }
        songTurn = .first
        isOpening = isFirst
        songTask?.cancel()
        songTask = Task { [weak self] in
            for turn in [SongTurn.buttons, .lyrics] {
                guard (try? await Task.sleep(for: .milliseconds(24))) != nil else { return }
                self?.take(turn)
            }
            self?.songTurn = nil
            self?.isOpening = false
        }
    }

    /// The name's other place, on a page that has nothing on it yet.
    fileprivate func hiddenWhileOpening(_ state: NowPlayingStageState) -> UIHostingController<AnyView>? {
        guard isOpening, self.state == nil else { return nil }
        let placement = rest(state)
        return placement.nameBelow.opacity == 0 ? nameBelow : placement.nameBeside.opacity == 0 ? nameBeside : nil
    }

    private func take(_ turn: SongTurn) {
        songTurn = turn
        let ready = waitingForTurn.filter { $0.value.turn <= turn }
        for id in ready.keys { waitingForTurn[id] = nil }
        for piece in ready.values { piece.hand() }
    }

    /// Nothing moves, and no finger is about to move anything.
    private var isStill: Bool { !look.isMoving && drag == nil && pinched == nil && paneTurnID == nil }

    /// The lyrics' next content, which a turning page takes once they are out of sight.
    fileprivate var waitingLyrics: (() -> Void)?

    fileprivate func show<Piece: View & Equatable>(
        _ piece: Piece, in host: UIHostingController<AnyView>, _ turn: SongTurn, _ environment: EnvironmentValues,
        _ surroundings: NowPlayingStageSurroundings, _ transaction: Transaction
    ) {
        let id = ObjectIdentifier(host)
        unseen[id] = nil
        waitingForTurn[id] = nil
        if let last = shown[id] as? Shown<Piece>, last.surroundings == surroundings, last.piece == piece,
            // `-SongbirdDebugSkip pieceCheck` hands every piece on each time, for comparing.
            !NowPlayingDebugSkip.skips("pieceCheck")
        {
            return
        }
        if shown[id] != nil, isOutOfSight(host) {
            unseen[id] = { [weak self, weak host] in
                guard let host else { return }
                var still = Transaction()
                still.disablesAnimations = true
                self?.hand(piece, to: host, environment, surroundings, still)
            }
            handUnseenLater()
            return
        }
        if let songTurn, turn > songTurn, isOpening || shown[id] != nil {
            waitingForTurn[id] = (
                turn,
                { [weak self, weak host] in
                    guard let host else { return }
                    self?.hand(piece, to: host, environment, surroundings, transaction)
                }
            )
            return
        }
        hand(piece, to: host, environment, surroundings, transaction)
    }

    private func hand<Piece: View & Equatable>(
        _ piece: Piece, to host: UIHostingController<AnyView>, _ environment: EnvironmentValues,
        _ surroundings: NowPlayingStageSurroundings, _ transaction: Transaction
    ) {
        let id = ObjectIdentifier(host)
        DebugBodyCount.tick("stage piece")
        shown[id] = Shown(piece: piece, surroundings: surroundings)
        var environment = environment
        if host === lyrics { sharpenLyrics(&environment) }
        // Handed on as it comes, a button that can't be used looks dimmed but VoiceOver doesn't say so. Written once
        // more, the same value is passed on to it.
        let isEnabled = environment.isEnabled
        environment.isEnabled = isEnabled
        // Hosting controllers start a new tree; forward the inherited objects and values together.
        let view = AnyView(piece.environment(\.self, environment))
        withTransaction(transaction) {
            if host === nameBelow || host === nameBeside {
                if let content = contents[id] { return content.view = view }
                let content = Content()
                content.view = view
                contents[id] = content
                host.rootView = AnyView(Root(content: content))
            } else {
                host.rootView = view
            }
        }
    }

    /// The name's other place, and the lyrics behind Up next, while the page is still.
    private func isOutOfSight(_ host: UIHostingController<AnyView>) -> Bool {
        // `-SongbirdDebugSkip underHold` hands them on at once, for comparing.
        guard isStill, !NowPlayingDebugSkip.skips("underHold") else { return false }
        return switch host {
        case nameBelow: nameBelowSurface.alpha == 0
        case nameBeside: nameBesideSurface.alpha == 0
        case lyrics: lyricsSurface.alpha == 0
        default: false
        }
    }

    /// Once the parts in sight have changed over to the new song, which is the busiest moment of the page.
    private func handUnseenLater() {
        guard unseenTask == nil else { return }
        unseenTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(1))) != nil, let self else { return }
            handUnseen()
            // Built again for the next turn of the cover, rather than drawn with every song until then.
            if state?.isTurned == false, drag == nil, look.turn == 0, look.notesAreWanted {
                look.notesAreWanted = false
            }
        }
    }

    private func handUnseen() {
        unseenTask?.cancel()
        unseenTask = nil
        let waiting = unseen
        unseen = [:]
        for hand in waiting.values { hand() }
    }

    /// Everything that waits, at once, when something is about to move: nothing old comes into sight or travels.
    private func handAll() {
        songTask?.cancel()
        take(.lyrics)
        songTurn = nil
        isOpening = false
        handUnseen()
    }

    /// An iPad shows the words up to twice as large as they are laid out, on a screen with two pixels a point: they
    /// were soft. Drawn with a phone's three they have as many pixels as there, and none of their layout changes.
    private func sharpenLyrics(_ environment: inout EnvironmentValues) {
        if environment.playerIsWide {
            environment.displayScale = 3
            if !lyrics.traitOverrides.contains(UITraitDisplayScale.self) { lyrics.traitOverrides.displayScale = 3 }
        } else if lyrics.traitOverrides.contains(UITraitDisplayScale.self) {
            lyrics.traitOverrides.remove(UITraitDisplayScale.self)
        }
    }

    fileprivate func showWaitingLyrics() {
        guard paneTurnID == nil, let waitingLyrics else { return }
        self.waitingLyrics = nil
        waitingLyrics()
    }

    // MARK: State

    func update(_ new: NowPlayingStageState) {
        look.isSideways = new.geometry.isSideways
        paneMask.fades = new.paneScrolls
        guard let old = state else {
            state = new
            look.turn = new.isTurned ? 180 : 0
            look.turnProbe.angle = look.turn
            layOut(new, growingOnly: false)
            place(rest(new), cornerSpring: nil)
            fadeNames(rest(new))
            applyPane(new)
            colorPageFrame(new)
            bar.show(rest(new).bar != nil, animated: false)
            placePage(new, spring: nil)
            refreshInteraction()
            return
        }
        guard old != new else { return }
        state = new
        // A song's colors come when its picture has loaded, which can be in the middle of a motion or a drag, as can
        // the word that it has no lyrics. They move nothing, so neither is touched.
        var recolored = old
        recolored.frameColor = new.frameColor
        recolored.paneScrolls = new.paneScrolls
        if recolored == new {
            colorPageFrame(new)
            return
        }
        // Another song's name is longer or shorter: the star and the menu go to its end as it comes in.
        var renamed = old
        renamed.geometry.nameWidth = new.geometry.nameWidth
        if renamed == new, old.geometry.nameWidth != nil, drag == nil, pinched == nil {
            followName(new)
            return
        }
        let rotates =
            old.geometry.isSideways != new.geometry.isSideways || old.geometry.isStacked != new.geometry.isStacked
        // The page under the finger is gone, and with it what the finger was dragging.
        if rotates { letGo() }
        if old.frameColor != new.frameColor { colorPageFrame(new) }
        if old.isArranged != new.isArranged {
            placePage(new, spring: rotates ? Self.spring : NowPlayingStageGeometry.arrangingSpring)
        } else if new.isArranged, old.geometry.arrangedPage != new.geometry.arrangedPage {
            placePage(new, spring: nil)
        }
        let turnIsHeld = if case .turn? = drag { true } else { false }
        if old.isTurned != new.isTurned, !turnIsHeld {
            turnCover(new, heading: new.isTurned ? SongArtworkFace.forward : SongArtworkFace.back)
        }
        // The finger has the pieces; letting go settles them where the new state wants them.
        guard drag == nil, pinched == nil else {
            hasMissedUpdate = true
            return
        }
        let rearranges = old.geometry.sidewaysLayout != new.geometry.sidewaysLayout && new.geometry.isSideways
        let moves = old.size != new.size || rotates || rearranges
        let movesBar = old.barIsAway != new.barIsAway && !new.geometry.isSideways
        // The lyrics come back from behind Up next with the right song's words.
        if movesBar || old.isTurned != new.isTurned || (old.showsQueue && !new.showsQueue) { handAll() }
        if moves { setMoving(true) }
        if rotates, !new.reduceMotion { turnPane() }
        let paneBefore = placement?.pane
        // The pane that comes into sight is there at its right size before it does.
        if old.showsQueue != new.showsQueue { layOutPane(new, isQueue: new.showsQueue, keepsHeight: false) }
        layOut(new, growingOnly: moves && !rotates, isMoving: moves, nameWaits: moves && !rotates)
        if moves || movesBar {
            settle()
        } else if old.geometry != new.geometry {
            // A turned page is measured in more than one pass, and the later ones only correct where it is going.
            UIView.performWithoutAnimation {
                place(rest(new), cornerSpring: nil, keepsFades: true)
                fadeNames(rest(new))
            }
        } else if old.isTurned != new.isTurned {
            settle(controls, to: rest(new).controls)
        }
        if old.showsQueue != new.showsQueue { tradePanes(new, from: paneBefore) }
        refreshInteraction()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Its bounds alone: a view that is drawn smaller has no frame to set.
        guard page.bounds.size != view.bounds.size else { return }
        page.bounds = CGRect(origin: .zero, size: view.bounds.size)
        pageFrame.frame = page.bounds.insetBy(dx: -12, dy: 0)
        paneWindow.frame = page.bounds
        for carrier in [lyricsDepth, queueSlide] {
            carrier.bounds = page.bounds
            carrier.center = CGPoint(x: page.bounds.midX, y: page.bounds.midY)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        hiddenPaneTask?.cancel()
        // A motion cut short here has no end of its own to say so.
        setMoving(false)
        #if DEBUG
        debugTask?.cancel()
        debugTask = nil
        #endif
    }

    #if DEBUG
    private var debugTask: Task<Void, Never>?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Self.debugCurrent = self
        guard debugTask == nil, ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStageDrags") else { return }
        debugTask = Task { [weak self] in await self?.debugPlayAll() }
    }
    #endif

    // MARK: Placing

    private func rest(
        _ state: NowPlayingStageState, size: NowPlayingStageSize? = nil
    ) -> NowPlayingStagePlacement {
        let size = size ?? state.size
        // On the way back to the big cover the bar comes back as well.
        var placement = state.geometry.placement(size, barIsAway: state.barIsAway && size >= state.size)
        clearPicture(&placement, state)
        return placement
    }

    /// Controls that sit on the picture have no place on the notes behind it, and leave it while nobody needs them.
    private func clearPicture(_ placement: inout NowPlayingStagePlacement, _ state: NowPlayingStageState) {
        guard placement.coverShade > 0, state.isTurned || look.coverIsClear else { return }
        placement.controls.opacity = 0
        if look.coverIsClear { placement.coverShade = 0 }
    }

    /// Gives each hosted piece its size for the state. A pane that gets smaller keeps its old size until the motion
    /// is over, so its last rows don't vanish while they are still in sight. `nameWaits`: in an iPad's bar the name has
    /// less room beside the small cover, and takes its new width while it is out of sight (`nameMakesWay`).
    private func layOut(
        _ state: NowPlayingStageState, growingOnly: Bool, isMoving: Bool = false, nameWaits: Bool = false
    ) {
        let placement = rest(state)
        UIView.performWithoutAnimation {
            size(
                coverSurface, cover,
                CGSize(width: state.geometry.coverSide, height: state.geometry.coverSide))
            for (host, surface, place) in [
                (nameBelow, nameBelowSurface, placement.nameBelow),
                (nameBeside, nameBesideSurface, placement.nameBeside),
            ] {
                // The one that is leaving keeps its line as it was until it is out of sight.
                if isMoving, place.opacity == 0 { continue }
                if nameWaits, !state.reduceMotion, state.geometry.isTablet, !state.geometry.isStacked { continue }
                size(surface, host, nameSize(place, state))
            }
            size(buttonsSurface, buttons, Self.buttonsSize)
            if let glass = placement.bar { bar.bounds = CGRect(origin: .zero, size: glass.size) }
            let side = NowPlayingStageFollowButton.side
            size(followSurface, followButton, CGSize(width: side, height: side))
        }
        layOutPane(state, isQueue: state.showsQueue, keepsHeight: growingOnly)
        // The pane out of sight follows once the page is still: laying out its rows as well made a turn of the phone
        // cost twice as much, for rows nobody sees.
        hiddenPaneTask?.cancel()
        guard !paneFits(state, isQueue: !state.showsQueue) else { return }
        hiddenPaneTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(900))) != nil, let self, let state = self.state,
                drag == nil, !look.isMoving
            else { return }
            layOutPane(state, isQueue: !state.showsQueue, keepsHeight: false)
        }
    }

    private func nameSize(_ place: NowPlayingStageNamePlace, _ state: NowPlayingStageState) -> CGSize {
        CGSize(
            width: max(1, (place.frame.width - NowPlayingStageGeometry.actionsWidth + 4) / place.scale),
            height: state.geometry.nameHeight)
    }

    private func paneSize(_ state: NowPlayingStageState, isQueue: Bool) -> CGSize {
        isQueue ? state.geometry.queueLayout(state.size) : state.geometry.lyricsLayout
    }

    private func paneFits(_ state: NowPlayingStageState, isQueue: Bool) -> Bool {
        (isQueue ? queueSurface : lyricsSurface).bounds.size == paneSize(state, isQueue: isQueue)
    }

    private func layOutPane(_ state: NowPlayingStageState, isQueue: Bool, keepsHeight: Bool) {
        guard paneTurnID == nil else { return }
        var size = paneSize(state, isQueue: isQueue)
        let surface = isQueue ? queueSurface : lyricsSurface
        if keepsHeight, isQueue, size.width == surface.bounds.width {
            size.height = max(size.height, surface.bounds.height)
        }
        UIView.performWithoutAnimation { self.size(surface, isQueue ? queue : lyrics, size) }
    }

    /// On its other side the page breaks the lyrics into other lines. They go out of sight for that, and the turn
    /// begins without waiting for them.
    private func turnPane() {
        let id = UUID()
        paneTurnID = id
        let options: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]
        UIView.animate(withDuration: 0.1, delay: 0, options: options) {
            for surface in [self.lyricsSurface, self.queueSurface, self.followSurface] { surface.alpha = 0 }
        } completion: { [weak self] _ in
            guard let self, let state = self.state, paneTurnID == id else { return }
            paneTurnID = nil
            showWaitingLyrics()
            layOutPane(state, isQueue: state.showsQueue, keepsHeight: false)
            UIView.animate(withDuration: 0.24, delay: 0.04, options: options) { self.applyPane(state) }
        }
    }

    private func size(_ surface: UIView, _ host: UIHostingController<AnyView>, _ size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        guard surface.bounds != bounds || host.view.frame != bounds else { return }
        surface.bounds = bounds
        host.view.frame = bounds
    }

    private func place(
        _ placement: NowPlayingStagePlacement, cornerSpring: TimeInterval?, keepsFades: Bool = false
    ) {
        placePieces(placement, cornerSpring: cornerSpring)
        for (row, place) in [(controls, placement.controls), (smallButtons, placement.smallButtons)] {
            if keepsFades, row.heading != nil { row.heading = place } else { set(row, place) }
        }
    }

    /// Everything but the two rows of buttons.
    private func placePieces(_ placement: NowPlayingStagePlacement, cornerSpring: TimeInterval?) {
        self.placement = placement
        placeCover(placement, cornerSpring: cornerSpring)
        placeRest(placement)
    }

    /// The cover and the name that follows its edge.
    private func placeCover(_ placement: NowPlayingStagePlacement, cornerSpring: TimeInterval?) {
        let coverScale = placement.cover.width / (state?.geometry.coverSide ?? 360)
        move(coverSurface, to: placement.cover.origin, scale: coverScale)
        place(nameBesideSurface, placement.nameBeside)
        // In an iPad's bar the star and the menu follow the name's end.
        if placement.controls.plan != nil { placeActions(placement) }

        // Either one draws the whole cover again, so under a finger both follow in a few steps: the corner once it is
        // off by more than the eye would catch, the picture's dissolving part in fifths. Letting go sets both.
        let isHeld = drag != nil && cornerSpring == nil
        let wanted = placement.coverRadius / max(0.01, coverScale)
        let radius = isHeld && abs(wanted - look.coverRadius) * coverScale < 1.5 ? look.coverRadius : wanted
        let shade = isHeld ? (placement.coverShade * 5).rounded() / 5 : placement.coverShade
        guard look.coverRadius != radius || look.shade != shade else { return }
        withAnimation(cornerSpring.map { .spring(duration: $0, bounce: 0) }) {
            look.coverRadius = radius
            look.shade = shade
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

    /// Carries the whole page to where it is arranged, and back, from wherever it shows. By its layer too: scaled by
    /// SwiftUI, every piece on it was told at each step that it had moved.
    private func placePage(_ state: NowPlayingStageState, spring: TimeInterval?) {
        let small = state.isArranged ? state.geometry.arrangedPage : nil
        let place = {
            self.move(
                self.page, to: small?.origin ?? .zero,
                scale: small.map { $0.width / max(1, state.geometry.size.width) } ?? 1)
            self.pageFrame.alpha = small == nil ? 0 : 1
        }
        let options: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]
        let id = UUID()
        pageMoveID = id
        let arrive: (Bool) -> Void = { [weak self] _ in
            guard let self, pageMoveID == id else { return }
            tellPiecesWhereTheyAre()
        }
        if let spring, !state.reduceMotion {
            UIView.animate(
                springDuration: spring, bounce: 0, initialSpringVelocity: 0, delay: 0, options: options,
                animations: place, completion: arrive)
        } else if spring != nil {
            UIView.animate(
                withDuration: 0.2, delay: 0, options: options.union(.curveEaseOut), animations: place,
                completion: arrive)
        } else {
            UIView.performWithoutAnimation(place)
            arrive(true)
        }
    }

    /// Moved by its layer, the page tells nobody. Fingers still land right, but a piece laid out while the page was
    /// small went on saying it was there, and VoiceOver pressed beside every button. Only a new center reaches the
    /// pieces, and the same one again isn't new.
    private func tellPiecesWhereTheyAre() {
        let center = page.center
        UIView.performWithoutAnimation {
            page.center = CGPoint(x: center.x + 1, y: center.y)
            page.center = center
        }
    }

    private func colorPageFrame(_ state: NowPlayingStageState) {
        let color = UIColor(state.frameColor)
        pageFrame.backgroundColor = color.withAlphaComponent(0.07)
        pageFrame.layer.borderColor = color.withAlphaComponent(0.35).cgColor
        bar.color = color
    }

    private func placeRest(_ placement: NowPlayingStagePlacement) {
        guard let state else { return }
        place(nameBelowSurface, placement.nameBelow)
        if placement.controls.plan == nil { placeActions(placement) }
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
            to: CGPoint(
                x: placement.pane.minX + state.geometry.queueInset(placement.pane)
                    - NowPlayingStageGeometry.queueMargin, y: placement.pane.minY))
        // At the lyrics' lower edge, or the Home indicator's where they run on under it.
        let followBottom = min(placement.pane.maxY, state.geometry.size.height - state.geometry.bottomInset) - 8
        move(
            followSurface,
            to: CGPoint(x: placement.pane.minX - 8, y: followBottom - NowPlayingStageFollowButton.side))
        if let x = placement.divider {
            divider.center = CGPoint(x: x, y: state.geometry.dividerY)
        }
        divider.alpha = placement.divider == nil ? 0 : 1
        placeBar(placement)
    }

    /// The star and the menu at the end of the name's row.
    private func placeActions(_ placement: NowPlayingStagePlacement) {
        // The last glyph lines up with the margin, not its touch area.
        move(
            buttonsSurface,
            to: CGPoint(
                x: placement.name.maxX - Self.buttonsSize.width + 9,
                y: placement.name.midY - Self.buttonsSize.height / 2))
    }

    /// They go to the end of another song's name, at the pace at which that name comes in.
    private func followName(_ state: NowPlayingStageState) {
        let target = rest(state)
        guard target.controls.plan != nil else { return }
        // After a skip a longer name is there at once, and the star stood over its last letters until it had made room.
        let makesRoom = placement.map { target.name.width > $0.name.width } ?? false
        placement = target
        // Only a name that ends at its buttons, with the cover at the other side, moves as well.
        UIView.performWithoutAnimation {
            if !look.isMoving { size(nameBesideSurface, nameBeside, nameSize(target.nameBeside, state)) }
        }
        let place = {
            self.place(self.nameBesideSurface, target.nameBeside)
            self.placeActions(target)
        }
        guard !state.reduceMotion else { return UIView.performWithoutAnimation(place) }
        UIView.animate(
            springDuration: makesRoom ? 0.2 : 0.45, bounce: 0, initialSpringVelocity: 0, delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState], animations: place)
    }

    /// The bar goes off the page and comes back as one with the rows on it. A row that is fading out of another place
    /// stays there.
    private func placeBar(_ placement: NowPlayingStagePlacement) {
        for row in [controls, smallButtons] where row.heading == nil {
            guard let shown = row.shown else { continue }
            move(row.surface, to: CGPoint(x: shown.frame.minX, y: shown.frame.minY + placement.barDrop))
        }
        guard let glass = placement.bar else { return }
        bar.isHidden = false
        move(bar, to: CGPoint(x: glass.minX, y: glass.minY + placement.barDrop))
    }

    /// Puts a row where it belongs right away, as under a finger.
    private func set(_ row: NowPlayingStageRow, _ place: NowPlayingStageRowPlace) {
        row.changeID = UUID()
        row.heading = nil
        row.followedOpacity = nil
        lay(row, for: place)
        row.surface.alpha = place.opacity
    }

    /// Under the line's drag a row takes its new width at every step while its place stays the same one. A row that
    /// would go elsewhere fades out, and waits for the finger to choose.
    private func follow(_ row: NowPlayingStageRow, _ place: NowPlayingStageRowPlace, isInReach: Bool) {
        // An iPad's bar stands still, also once the cover is about to go.
        let stands = state?.geometry.isTablet == true && row.shown?.matches(place) == true
        let stays = stands || isInReach && row.shown?.isSamePlace(as: place) != false
        if stays { lay(row, for: place) }
        let opacity = stays ? place.opacity : 0
        guard row.followedOpacity != opacity else { return }
        row.followedOpacity = opacity
        UIView.animate(withDuration: 0.12, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            row.surface.alpha = opacity
        }
    }

    /// After a few quiet seconds the buttons are as faint as the line beside the cover. They still work: only how
    /// they show changes, on their own views, so a row can fade to another place meanwhile.
    private func dimControls(_ isDim: Bool) {
        let options: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]
        UIView.animate(withDuration: isDim ? 0.9 : 0.15, delay: 0, options: options) {
            for host in [self.controls.host, self.smallButtons.host, self.buttons] {
                host.view.alpha = isDim ? NowPlayingStageDividerView.quiet : 1
            }
        }
    }

    /// Buttons that sit on the cover come or go, and the picture's lower part goes or comes with them.
    private func showOrClearPicture() {
        guard let state else { return }
        // Letting go settles the page as it should be by then.
        guard drag == nil, pinched == nil else {
            hasMissedUpdate = true
            return
        }
        guard !look.isMoving else {
            settle()
            return
        }
        let target = rest(state)
        placement = target
        settle(controls, to: target.controls)
        withAnimation(.easeInOut(duration: look.coverIsClear ? 0.5 : 0.22)) { look.shade = target.coverShade }
        refreshInteraction()
    }

    private func lay(_ row: NowPlayingStageRow, for place: NowPlayingStageRowPlace) {
        guard row.shown.map({ !$0.matches(place) }) ?? true else { return }
        row.shown = place
        UIView.performWithoutAnimation {
            size(row.surface, row.host, place.frame.size)
            move(row.surface, to: CGPoint(x: place.frame.minX, y: place.frame.minY + (placement?.barDrop ?? 0)))
        }
        if row === controls, look.controlsAreOneLine != place.isOneLine { look.controlsAreOneLine = place.isOneLine }
        guard row === controls, look.barPlan != place.plan else { return }
        look.barPlan = place.plan
        row.surface.takesTouch = place.plan.map { plan in { plan.contains($0) } }
    }

    /// Lets a row fade to its next place. Stopped on the way, it comes back from as faint as it is.
    private func settle(_ row: NowPlayingStageRow, to place: NowPlayingStageRowPlace, waits: Bool = false) {
        let id = UUID()
        row.changeID = id
        row.heading = nil
        row.followedOpacity = nil
        let options: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]
        func enter(_ place: NowPlayingStageRowPlace, delay: TimeInterval) {
            lay(row, for: place)
            UIView.animate(withDuration: 0.22, delay: delay, options: options) {
                row.surface.alpha = place.opacity
            }
        }
        guard let shown = row.shown, !shown.matches(place) else {
            enter(place, delay: 0)
            return
        }
        row.heading = place
        UIView.animate(withDuration: row.surface.alpha > 0.01 ? 0.1 : 0, delay: 0, options: options) {
            row.surface.alpha = 0
        } completion: { _ in
            guard row.changeID == id, let place = row.heading else { return }
            row.heading = nil
            enter(place, delay: waits ? 0.2 : 0.06)
        }
    }

    private func applyPane(_ state: NowPlayingStageState) {
        guard paneTurnID == nil else { return }
        lyricsSurface.alpha = state.showsQueue ? 0 : 1
        queueSurface.alpha = state.showsQueue ? 1 : 0
        followSurface.alpha = state.showsQueue ? 0 : 1
    }

    /// Up next slides up from under the pane and back down there, whatever it takes the place of, and the lyrics sink
    /// back behind it. Out of sight both lie in place again: the next song's card takes its part of the colors behind
    /// it from where it was laid out.
    private func tradePanes(_ state: NowPlayingStageState, from paneBefore: CGRect?) {
        guard paneTurnID == nil else { return }
        let options: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]
        guard !state.reduceMotion else {
            UIView.animate(withDuration: 0.22, delay: 0, options: options) { self.applyPane(state) }
            return
        }
        let id = UUID()
        paneTradeID = id
        let pane = rest(state).pane
        let under = CATransform3DMakeTranslation(0, (state.showsQueue ? paneBefore ?? pane : pane).height, 0)
        let sunk = sunkLyrics(in: pane)
        func isOutOfSight(_ surface: UIView) -> Bool { (surface.layer.presentation() ?? surface.layer).opacity < 0.01 }
        UIView.performWithoutAnimation {
            if state.showsQueue, isOutOfSight(queueSurface) { queueSlide.layer.transform = under }
            if !state.showsQueue, isOutOfSight(lyricsSurface) { lyricsDepth.layer.transform = sunk }
        }
        UIView.animate(
            springDuration: Self.paneSpring, bounce: 0, initialSpringVelocity: 0, delay: 0, options: options
        ) {
            self.applyPane(state)
            self.queueSlide.layer.transform = state.showsQueue ? CATransform3DIdentity : under
            self.lyricsDepth.layer.transform = state.showsQueue ? sunk : CATransform3DIdentity
        } completion: { [weak self] _ in
            guard let self, paneTradeID == id else { return }
            UIView.performWithoutAnimation {
                self.queueSlide.layer.transform = CATransform3DIdentity
                self.lyricsDepth.layer.transform = CATransform3DIdentity
            }
        }
    }

    /// A little smaller, around a point in the lyrics' upper part, where the line being sung is.
    private func sunkLyrics(in pane: CGRect) -> CATransform3D {
        let point = CGPoint(
            x: pane.midX - page.bounds.midX, y: pane.minY + pane.height * 0.3 - page.bounds.midY)
        let away = CATransform3DMakeTranslation(point.x, point.y, 0)
        return CATransform3DTranslate(CATransform3DScale(away, 0.93, 0.93, 1), -point.x, -point.y, 0)
    }

    private func fadeNames(_ placement: NowPlayingStagePlacement) {
        nameFadeID = UUID()
        nameBelowSurface.alpha = placement.nameBelow.opacity
        nameBesideSurface.alpha = placement.nameBeside.opacity
        buttonsSurface.alpha = placement.actionsOpacity
    }

    /// The same fades in the spring's own time: the name under the cover shows only while the cover is large.
    private func swapNames(_ placement: NowPlayingStagePlacement) {
        let options: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]
        nameFadeID = UUID()
        if buttonsSurface.alpha != placement.actionsOpacity {
            UIView.animate(withDuration: 0.18, delay: 0.08, options: options) {
                self.buttonsSurface.alpha = placement.actionsOpacity
            }
        }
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

    /// In an iPad's bar the name and its buttons move aside for the small cover, or into the room it leaves. The cover
    /// crosses their row meanwhile, so they are out of sight until it has.
    private func nameMakesWay(_ placement: NowPlayingStagePlacement, coverComes: Bool) {
        let options: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]
        let id = UUID()
        nameFadeID = id
        let surfaces = [nameBesideSurface, buttonsSurface]
        nameBelowSurface.alpha = placement.nameBelow.opacity
        let isSeen = surfaces.contains { ($0.layer.presentation() ?? $0.layer).opacity > 0.01 }
        UIView.animate(withDuration: !isSeen ? 0 : coverComes ? 0.1 : 0.06, delay: 0, options: options) {
            for surface in surfaces { surface.alpha = 0 }
        } completion: { [weak self] _ in
            guard let self, nameFadeID == id, let state = self.state else { return }
            let target = rest(state)
            UIView.performWithoutAnimation {
                self.size(self.nameBesideSurface, self.nameBeside, self.nameSize(target.nameBeside, state))
            }
            UIView.animate(withDuration: 0.18, delay: coverComes ? 0.17 : 0.07, options: options) {
                self.nameBesideSurface.alpha = target.nameBeside.opacity
                self.buttonsSurface.alpha = target.actionsOpacity
            }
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
            // Off the page it would still blur what moves behind it for every frame.
            bar.isHidden = target.bar == nil || target.barDrop > 0
            reportControls()
        }
        // The page has just turned upright: the bar comes up where it belongs, rather than traveling there.
        if target.bar != nil, !bar.isShown { UIView.performWithoutAnimation { placeBar(target) } }
        bar.show(target.bar != nil, animated: true)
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
        let change = placement?.coverChange(to: target) ?? .stays
        if let placement, paneTurnID == nil, target.hasBarPlan(orOn: placement),
            placement.coversName(onTheWayTo: target) || target.isElsewhere(than: placement)
        {
            nameMakesWay(target, coverComes: target.cover.width < placement.cover.width)
        } else {
            swapNames(target)
        }
        for (row, place) in [(controls, target.controls), (smallButtons, target.smallButtons)] {
            settle(
                row, to: place,
                // While the page turns the lyrics are out of sight, and in nothing's way.
                waits: paneTurnID == nil
                    && NowPlayingStageRowPlace.enteringBegins(
                        place.frame, from: placement?.pane ?? target.pane, to: target.pane) > 0.5
            )
        }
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
        if isMoving { handAll() }
        if look.isMoving != isMoving { look.isMoving = isMoving }
        stillness?.setMoving(isMoving)
    }

    /// Pieces out of sight take no touches and aren't read out.
    private func refreshInteraction() {
        guard let state else { return }
        let rest = rest(state)
        for (host, isActive) in [
            (lyrics, !state.showsQueue), (queue, state.showsQueue), (followButton, !state.showsQueue),
            (nameBelow, rest.nameBelow.opacity > 0), (nameBeside, rest.nameBeside.opacity > 0),
            (controls.host, rest.controls.opacity > 0 && rest.barDrop == 0),
            (smallButtons.host, rest.smallButtons.opacity > 0 && rest.barDrop == 0), (cover, true), (buttons, true),
        ] {
            host.view.isUserInteractionEnabled = isActive && !state.isArranging
            host.view.accessibilityElementsHidden = !isActive
        }
        divider.isHeld = state.isArranging || isDividing
        divider.isUserInteractionEnabled = rest.divider != nil
        divider.isAccessibilityElement = rest.divider != nil
        divider.accessibilityValue =
            state.size == .full
            ? String(localized: "No cover")
            : Double(state.geometry.sidewaysCover / state.geometry.widestSidewaysCover)
                .formatted(.percent.precision(.fractionLength(0)))
        reportControls()
    }

    private func reportControls() {
        guard let state, view.window != nil else { return }
        let rest = rest(state)
        let rows = [rest.controls, rest.smallButtons].filter { $0.opacity > 0 && rest.barDrop == 0 }.map(\.frame)
        let frame = rows.reduce(CGRect.null) { $0.union($1) }
        actions.onControlsFrame(frame.isNull ? .zero : page.convert(frame, to: nil))
    }

    // MARK: Turning the cover

    private func wantNotes() {
        if !look.notesAreWanted { look.notesAreWanted = true }
    }

    /// The part of the big cover that can only be turned over: a tap on the buttons that sit on it wants no notes.
    private func landsOnPicture(_ point: CGPoint) -> Bool {
        guard let placement, state?.size == .half, placement.cover.contains(point) else { return false }
        return ![placement.controls, placement.smallButtons].contains { $0.opacity > 0 && $0.contains(point) }
    }

    /// Turns the cover to the side the state wants from the angle it shows, whichever turn or finger it was in.
    private func turnCover(_ state: NowPlayingStageState, heading: Double?) {
        if heading != nil, !look.notesAreWanted {
            // Turned from the menu or by VoiceOver, without a finger on it first: the notes are finished before the
            // turn begins, so none of its frames waits for them.
            wantNotes()
            coverSurface.layoutIfNeeded()
        }
        let id = UUID()
        turnID = id
        let rest = state.isTurned ? 180.0 : 0
        guard !state.reduceMotion else {
            withAnimation(.easeOut(duration: 0.2)) { look.turn = rest }
            return
        }
        let end = NowPlayingStageDrag.restAngle(isTurned: state.isTurned, from: look.turnProbe.angle, heading: heading)
        withAnimation(.spring(duration: 0.5, bounce: 0.12), completionCriteria: .removed) {
            look.turn = end
        } completion: { [weak self] in
            guard let self, turnID == id else { return }
            if case .turn? = drag { return }
            look.turn = rest
        }
    }

    // MARK: Dragging

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let state else { return true }
        switch recognizer {
        case pinch:
            let pane = rest(state).pane
            return drag == nil && state.geometry.isSideways && !state.showsQueue
                && pane.contains(pinch.location(in: page))
        case hold:
            return drag == nil && state.geometry.isSideways && !state.isArranging
                && canHold(at: hold.location(in: page), state)
        case arrangedTap:
            // The buttons rest while the page is arranged. A tap on one did nothing at all, as if the player were stuck.
            return state.isArranging && !isOnLine(arrangedTap.location(in: page), rest(state), state, reach: 34)
        case pan:
            guard pinched == nil else { return false }
            let translation = pan.translation(in: page)
            let location = pan.location(in: page)
            let velocity = pan.velocity(in: page)
            // A swipe that arrives in one step, as after a busy moment, has no speed yet: only its way tells.
            allowedZone = zone(
                at: CGPoint(x: location.x - translation.x, y: location.y - translation.y),
                velocity: velocity == .zero ? translation : velocity)
            return allowedZone != nil
        default: return true
        }
    }

    /// The parts of the page that have no longer touch of their own.
    private func canHold(at point: CGPoint, _ state: NowPlayingStageState) -> Bool {
        let rest = rest(state)
        let isOnRow = [rest.controls, rest.smallButtons].contains { $0.opacity > 0 && $0.contains(point) }
        // A finger that rests on the line before it moves is still about to drag it.
        return !isOnRow && !rest.pane.contains(point) && !state.isTurned && !isOnLine(point, rest, state, reach: 22)
    }

    private func isOnLine(
        _ point: CGPoint, _ placement: NowPlayingStagePlacement, _ state: NowPlayingStageState, reach: CGFloat
    ) -> Bool {
        guard let x = placement.divider else { return false }
        return abs(point.x - x) < reach
            && abs(point.y - state.geometry.dividerY) < NowPlayingStageDividerView.height / 2
    }

    /// A ruler that scrolls sideways, as the one for the lyrics' timing, keeps its drags.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard recognizer === pan else { return true }
        if landsOnPicture(touch.location(in: page)) { wantNotes() }
        var touched = touch.view
        while let current = touched, current !== page {
            if let scroll = current as? UIScrollView, scroll.isScrollEnabled,
                scroll.contentSize.width > scroll.bounds.width + 1
            {
                return false
            }
            touched = current.superview
        }
        return true
    }

    private enum Zone: Equatable {
        case pull(isUpright: Bool)
        case turn, divide, bar, song
        /// Down at a slant, where iOS's own pull doesn't take the player: this page's does.
        case close
    }

    /// What a finger that starts here and moves this way takes hold of.
    private func zone(at point: CGPoint, velocity: CGPoint) -> Zone? {
        guard let state else { return nil }
        let placement = rest(state)
        let isUpright = abs(velocity.y) > abs(velocity.x)
        if !isUpright, isOnLine(point, placement, state, reach: state.isArranging ? 34 : 22) { return .divide }
        guard !state.isArranging else { return nil }
        // In an iPad's bar the name and the small cover, which a swipe changes songs on, begin right under it.
        let isOnPosition =
            placement.controls.plan.map {
                placement.controls.frame.contains(point) && point.y < placement.controls.frame.minY + $0.rowTop
            }
            ?? (placement.controls.opacity > 0
                && look.scrubberFrame.insetBy(dx: -8, dy: -10).contains(page.convert(point, to: controls.host.view)))
        // Up next is a page of its own, whose bar stays: down goes back to the cover there.
        if !state.barIsAway, !state.showsQueue, placement.bar?.contains(point) == true,
            NowPlayingStageDrag.takesBar(velocity: velocity, isOnPosition: isOnPosition)
        {
            return .bar
        }
        if isOnPosition { return nil }
        if isOnSmallCover(point, placement, state), NowPlayingStageDrag.pullsSmallCover(velocity) {
            return .pull(isUpright: true)
        }
        if isUpright {
            // The lyrics, Up next and the notes scroll.
            let scrolls = state.paneScrolls && placement.pane.insetBy(dx: -20, dy: 0).contains(point)
            let isOnCover = placement.cover.contains(point)
            guard !scrolls, !(state.isTurned && isOnCover) else { return nil }
            if NowPlayingStageDrag.beginsUpright(
                velocity: velocity, size: state.size,
                isOnSmallCover: isOnCover && state.geometry.pullsSmallCoverDown)
            {
                return .pull(isUpright: true)
            }
            // Without motion the player has no pull of iOS's.
            return state.reduceMotion && velocity.y > 0 || NowPlayingStageDrag.pullsPlayerAtSlant(velocity)
                ? .close : nil
        }
        guard NowPlayingStageDrag.begins(velocity: velocity, startX: page.convert(point, to: nil).x) else { return nil }
        // A swipe on the name, or on the small cover beside it, changes songs.
        if placement.nameArea.insetBy(dx: 0, dy: -6).contains(point) {
            return NowPlayingStageDrag.swipes(velocity) ? .song : velocity.y > 0 ? .close : nil
        }
        if placement.cover.contains(point) {
            if NowPlayingStageDrag.swipes(velocity) { return state.size == .full ? .song : .turn }
            return velocity.y > 0 && !state.isTurned ? .close : nil
        }
        guard placement.pane.insetBy(dx: -20, dy: 0).contains(point) else { return nil }
        // Up next's rows have swipes of their own. Where a row has none that way the drag is a pull: left to the
        // row, letting go of it counted as a tap and played the song.
        if state.showsQueue, let list = queueList(at: point),
            list.takesDrag?(page.convert(point, to: list), velocity.x > 0) == true
        {
            return nil
        }
        return .pull(isUpright: false)
    }

    /// With the room around the cover that a thumb reaching for the page's corner lands on.
    private func isOnSmallCover(
        _ point: CGPoint, _ placement: NowPlayingStagePlacement, _ state: NowPlayingStageState
    ) -> Bool {
        guard state.size == .full, state.geometry.pullsSmallCoverDown, !placement.pane.contains(point) else {
            return false
        }
        let cover = placement.cover
        return CGRect(x: cover.minX - 24, y: cover.minY - 12, width: cover.width + 24, height: cover.height + 20)
            .contains(point)
    }

    private func queueList(at point: CGPoint) -> QueueNativeCollectionView? {
        var touched = page.hitTest(point, with: nil)
        while let current = touched, current !== page {
            if let list = current as? QueueNativeCollectionView { return list }
            touched = current.superview
        }
        return nil
    }

    private var allowedZone: Zone?
    private var takenZone: Zone?
    /// The drag began on the small cover, where it can still change between the pull and the swipe.
    private var beganOnSmallCover = false
    /// What a pull had gone down already when it was still taken for a swipe: the pieces move on from where they are,
    /// but it counts once the finger lets go.
    private var pulledBefore: CGFloat = 0
    /// How far a drag for another song has to go, from where it began.
    private var songTravel = NowPlayingSongSwipe.titleTravel
    private var isDividing: Bool { if case .divide? = drag { true } else { false } }

    @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: page)
        let velocity = recognizer.velocity(in: page)
        func along(_ point: CGPoint) -> CGFloat {
            takenZone == .pull(isUpright: true) || takenZone == .bar ? point.y : point.x
        }
        switch recognizer.state {
        case .began:
            let location = recognizer.location(in: page)
            let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            // What it was allowed to begin as. Its way so far says nothing yet: iOS leaves out the points it took to
            // tell the drag from a tap, and what is left of a slanted one can be sideways alone.
            takenZone = allowedZone ?? .pull(isUpright: abs(velocity.y) > abs(velocity.x))
            beganOnSmallCover = state.map { isOnSmallCover(start, rest($0), $0) } ?? false
            pulledBefore = 0
            if takenZone == .song, let state {
                songTravel =
                    rest(state).cover.contains(start)
                    ? NowPlayingSongSwipe.coverTravel : NowPlayingSongSwipe.titleTravel
                return dragSong(.moved, translation, velocity)
            }
            if takenZone == .close {
                beginSlantedPull(at: start)
                return slantedPull.move(translation)
            }
            beginDrag(takenZone ?? .pull(isUpright: true))
            moveDrag(along(translation))
        case .changed
        where beganOnSmallCover && takenZone == .song
            && NowPlayingStageDrag.pullsSmallCover(translation) && translation.y > 20:
            dragSong(.cancelled, translation, velocity)
            pulledBefore = translation.y
            recognizer.setTranslation(.zero, in: page)
            takenZone = .pull(isUpright: true)
            beginDrag(.pull(isUpright: true))
        case .changed
        where beganOnSmallCover && takenZone == .pull(isUpright: true) && pulledBefore == 0
            && NowPlayingStageDrag.pullBecomesSwipe(translation):
            endDrag(0, velocity: 0)
            recognizer.setTranslation(.zero, in: page)
            takenZone = .song
            songTravel = NowPlayingSongSwipe.coverTravel
            dragSong(.moved, .zero, velocity)
        case .changed
        where (takenZone == .song || takenZone == .turn)
            && NowPlayingStageDrag.swipeBecomesPull(translation):
            if takenZone == .song { dragSong(.cancelled, translation, velocity) } else { endDrag(0, velocity: 0) }
            takenZone = .close
            recognizer.setTranslation(.zero, in: page)
            beginSlantedPull(at: recognizer.location(in: page))
        case .changed where takenZone == .close: slantedPull.move(translation)
        case .ended where takenZone == .close: endSlantedPull(after: translation.y, velocity: velocity)
        case .cancelled where takenZone == .close, .failed where takenZone == .close:
            endSlantedPull(after: 0, velocity: .zero)
        case .changed where takenZone == .song: dragSong(.moved, translation, velocity)
        case .ended where takenZone == .song: dragSong(.ended, translation, velocity)
        case .cancelled where takenZone == .song, .failed where takenZone == .song:
            dragSong(.cancelled, translation, velocity)
        case .changed:
            moveDrag(along(translation))
        case .ended:
            let before = takenZone == .pull(isUpright: true) ? pulledBefore : 0
            endDrag(along(translation) + before, velocity: along(velocity))
        case .cancelled, .failed:
            endDrag(0, velocity: 0)
        default:
            break
        }
    }

    private let slantedPull = NowPlayingSlantedPull()

    private func beginSlantedPull(at point: CGPoint) {
        guard state?.reduceMotion == false else { return }
        actions.onSlantedPull(true)
        slantedPull.begin(in: page, at: point)
    }

    private func endSlantedPull(after drop: CGFloat, velocity: CGPoint) {
        takenZone = nil
        let closes = NowPlayingStageDrag.closesPlayer(after: drop, velocity: velocity.y)
        if !closes { actions.onSlantedPull(false) }
        slantedPull.end(closes: closes, velocity: velocity) { actions.onClose() }
    }

    /// The song's own swipe does the rest; no piece of the page moves with it. The page takes the drag so that iOS's
    /// swipe back, which reaches as far in as the small cover, doesn't close the player instead.
    private func dragSong(_ phase: NowPlayingSongDrag.Phase, _ translation: CGPoint, _ velocity: CGPoint) {
        if phase != .moved { takenZone = nil }
        actions.onSong(
            NowPlayingSongDrag(
                phase: phase, translation: CGSize(width: translation.x, height: translation.y),
                predicted: CGSize(width: translation.x + velocity.x / 4, height: translation.y + velocity.y / 4),
                travel: songTravel))
    }

    private func beginDrag(_ zone: Zone) {
        guard let state else { return }
        switch zone {
        case .song, .close: break
        case .turn:
            wantNotes()
            turnID = UUID()
            // Taken over at the angle it shows, also in the middle of a turn.
            let caught = look.turnProbe.angle
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { look.turn = caught }
            drag = .turn(caught)
        case .pull(let isUpright):
            let caught = catchPieces()
            drag = .pull(caught, isUpright: isUpright)
            setMoving(true)
            // The rows a larger pane uncovers have to be there before the finger gets to them.
            let full = state.geometry.queueLayout(.full)
            if state.showsQueue, queueSurface.bounds.width == full.width {
                UIView.performWithoutAnimation { size(queueSurface, queue, full) }
            }
            place(caught, cornerSpring: nil)
            fadeNames(caught)
        case .divide:
            // Dragging the line moves the buttons too: they are there to be seen.
            look.coverIsClear = false
            let wasMoving = look.isMoving
            let caught = catchPieces()
            drag = .divide(
                state.size == .full ? 0 : state.geometry.sidewaysCover, caught: wasMoving ? caught : nil)
            divider.isHeld = true
            setMoving(true)
            place(caught, cornerSpring: nil)
            fadeNames(caught)
        case .bar:
            let caught = catchPieces()
            drag = .bar(caught)
            place(caught, cornerSpring: nil)
            fadeNames(caught)
        }
    }

    /// Ends a drag or a pinch where it is, without what it would have asked for.
    private func letGo() {
        guard drag != nil || pinched != nil || takenZone == .song || takenZone == .close else { return }
        let wasTurning = if case .turn? = drag { true } else { false }
        // The song's swipe is told here: once the zone is forgotten, the recognizer's own end no longer reaches it.
        if takenZone == .song { dragSong(.cancelled, .zero, .zero) }
        if takenZone == .close { endSlantedPull(after: 0, velocity: .zero) }
        drag = nil
        pinched = nil
        takenZone = nil
        hasMissedUpdate = false
        for recognizer in [pan, pinch] where recognizer.state == .began || recognizer.state == .changed {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
        if wasTurning, let state { turnCover(state, heading: nil) }
    }

    /// Stops every piece where it shows, also in the middle of a spring.
    private func catchPieces() -> NowPlayingStagePlacement {
        let caught = placementOnScreen() ?? state.map { rest($0) }
        nameFadeID = UUID()
        // The spring's own end has nothing left to do: letting go starts another.
        motionID = UUID()
        for surface in [
            coverSurface, nameBelowSurface, nameBesideSurface, buttonsSurface, paneWindow, lyricsDepth, queueSlide,
            lyricsSurface, queueSurface, followSurface, controls.surface, smallButtons.surface, divider, bar,
        ] { surface.layer.removeAllAnimations() }
        paneMask.stop()
        return caught
            ?? NowPlayingStageGeometry(size: .zero, bottomInset: 0, isSideways: false, nameHeight: 0)
            .placement(.half)
    }

    private func moveDrag(_ translation: CGFloat) {
        guard let state, let drag, !state.reduceMotion else { return }
        switch drag {
        case .turn(let caught):
            look.turn = caught + NowPlayingStageDrag.turn(translation)
        case .divide(let start, let caught):
            let cover = dividedCover(state.geometry, start: start, translation: translation)
            let divided = divided(state, cover: cover, caught: caught, translation: translation)
            placePieces(divided, cornerSpring: nil)
            // Rows are as wide as their pane at every moment. Laid out only once the line was let go, they ran on under
            // the page's edge, or left it empty, all the way there.
            if state.showsQueue, paneTurnID == nil {
                let rows = state.geometry.queueLayout(in: divided.pane)
                UIView.performWithoutAnimation { size(queueSurface, queue, rows) }
            }
            // Under its smallest size the cover comes down over the name's row.
            if divided.controls.plan != nil {
                fadeNames(divided)
                sizeHiddenName(divided, state)
            }
            let isInReach = cover >= state.geometry.smallestSidewaysCover
            follow(controls, divided.controls, isInReach: isInReach)
            follow(smallButtons, divided.smallButtons, isInReach: isInReach)
        case .pull(let caught, let isUpright):
            let heading = NowPlayingStageDrag.heading(from: state.size, translation: translation)
            guard heading != state.size else {
                // Nothing further that way: the page gives a little and comes back.
                var held = caught
                if isUpright {
                    held.cover.origin.y += translation * 0.15
                } else {
                    held.pane.origin.x += translation * 0.15
                }
                place(held, cornerSpring: nil)
                fadeNames(held)
                return
            }
            let pulled = caught.mixed(
                with: rest(state, size: heading),
                by: abs(translation) / state.geometry.travel(isUpright: isUpright))
            place(pulled, cornerSpring: nil)
            fadeNames(pulled)
            if pulled.hasBarPlan(orOn: caught) { sizeHiddenName(pulled, state) }
        case .bar(let caught):
            let pushed = pushed(state, from: caught, by: translation)
            place(pushed, cornerSpring: nil)
            fadeNames(pushed)
        }
    }

    /// Once the cover under a finger has put the name in an iPad's bar out of sight, the name gets the room it has at
    /// the end the cover is nearer to: with the other one it would come back under the star, or cut short.
    private func sizeHiddenName(_ placement: NowPlayingStagePlacement, _ state: NowPlayingStageState) {
        guard placement.nameBeside.opacity == 0 else { return }
        let small = rest(state, size: .full)
        let isNearBar = placement.cover.minY > (rest(state, size: .half).cover.minY + small.cover.minY) / 2
        size(
            nameBesideSurface, nameBeside, nameSize((isNearBar ? small : rest(state, size: .half)).nameBeside, state))
    }

    /// The page with the bar this far under where it was caught, and the lyrics' lower edge following it.
    private func pushed(
        _ state: NowPlayingStageState, from caught: NowPlayingStagePlacement, by translation: CGFloat
    ) -> NowPlayingStagePlacement {
        if translation >= 0 {
            let away = state.geometry.placement(state.size, barIsAway: true)
            return caught.mixed(with: away, by: translation / max(1, away.barDrop - caught.barDrop))
        }
        if caught.barDrop > 1 { return caught.mixed(with: rest(state), by: -translation / caught.barDrop) }
        // Nothing further up: it gives a little and comes back.
        var held = caught
        held.barDrop = translation * 0.12
        return held
    }

    /// The cover's width once the line beside it was dragged this far.
    private func dividedCover(_ geometry: NowPlayingStageGeometry, start: CGFloat, translation: CGFloat) -> CGFloat {
        let wanted = start + (geometry.sidewaysLayout.coverIsLeading ? translation : -translation)
        return min(geometry.widestSidewaysCover, max(0, wanted))
    }

    private func divided(
        _ state: NowPlayingStageState, cover: CGFloat, caught: NowPlayingStagePlacement?, translation: CGFloat
    ) -> NowPlayingStagePlacement {
        var target = state.geometry.divided(cover: cover, from: rest(state))
        clearPicture(&target, state)
        guard let caught else { return target }
        // Pieces caught on their way join the finger within its first bit of travel. The rows of buttons follow it by
        // themselves.
        var placement = caught.mixed(with: target, by: abs(translation) / 60)
        placement.controls = target.controls
        placement.smallButtons = target.smallButtons
        return placement
    }

    private func endDrag(_ translation: CGFloat, velocity: CGFloat) {
        guard let drag, var new = state else { return }
        self.drag = nil
        takenZone = nil
        let catchesUp = hasMissedUpdate
        hasMissedUpdate = false
        switch drag {
        case .turn:
            // The page can have changed under the finger: lyrics that fill it leave the cover no notes to turn to.
            let turns = new.size != .full && NowPlayingStageDrag.turnsCover(after: translation, velocity: velocity)
            if turns {
                new.isTurned.toggle()
                state = new
            }
            turnCover(new, heading: turns ? Double(translation) : nil)
            settle(controls, to: rest(new).controls)
            if catchesUp {
                layOut(new, growingOnly: false)
                applyPane(new)
                settle()
            }
            refreshInteraction()
            if turns { actions.onTurn(new.isTurned) }
        case .divide(let start, _):
            divider.isHeld = new.isArranging
            let cover = dividedCover(new.geometry, start: start, translation: translation)
            // Let go near its smallest size the cover stays; well under it, or thrown that way, it goes.
            let away = new.geometry.sidewaysLayout.coverIsLeading ? -velocity : velocity
            let smallest = new.geometry.smallestSidewaysCover
            let goes = cover < smallest * 0.7 || (cover < smallest * 1.5 && away > 700)
            let changesSize = goes != (new.size == .full)
            new.size = goes ? .full : .half
            if !goes { new.geometry = new.geometry.withCover(cover) }
            state = new
            layOut(new, growingOnly: false, isMoving: true, nameWaits: changesSize)
            settle()
            applyPane(new)
            refreshInteraction()
            if !goes { actions.onCoverShare(new.geometry.sidewaysLayout.coverShare) }
            if changesSize { actions.onSize(new.size) }
        case .bar(let caught):
            let drop = caught.barDrop + translation
            let goes = NowPlayingStageDrag.putsBarAway(after: drop, velocity: velocity)
            new.barIsAway = goes
            state = new
            if catchesUp { layOut(new, growingOnly: false) }
            settle(
                velocity: NowPlayingStageDrag.approach(
                    after: drop, velocity: velocity, travel: new.geometry.barTravel, changesSize: goes))
            if catchesUp {
                turnCover(new, heading: nil)
                applyPane(new)
            }
            refreshInteraction()
            if goes { actions.onBarAway() }
        case .pull(_, let isUpright):
            let size = NowPlayingStageDrag.size(after: translation, velocity: velocity, from: new.size)
            let changed = size != new.size
            if size < new.size { new.barIsAway = false }
            new.size = size
            state = new
            layOut(new, growingOnly: !catchesUp, isMoving: !catchesUp, nameWaits: changed)
            settle(
                velocity: NowPlayingStageDrag.approach(
                    after: translation, velocity: velocity, travel: new.geometry.travel(isUpright: isUpright),
                    changesSize: changed))
            if catchesUp {
                turnCover(new, heading: nil)
                applyPane(new)
            }
            refreshInteraction()
            if changed {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                actions.onSize(size)
            }
        }
    }

    @objc private func tapDivider(_ recognizer: UITapGestureRecognizer) {
        guard let state, drag == nil else { return }
        actions.onSize(state.size == .full ? .half : .full)
    }

    /// VoiceOver's swipes up and down on the line, a step at a time.
    private func adjustCover(grows: Bool) {
        guard let state, state.geometry.isSideways else { return }
        let share = state.geometry.sidewaysLayout.coverShare
        guard state.size == .half else {
            if grows { actions.onSize(.half) }
            return
        }
        let next = share + (grows ? 0.12 : -0.12)
        if next * state.geometry.widestSidewaysCover < state.geometry.smallestSidewaysCover {
            actions.onSize(.full)
        } else {
            actions.onCoverShare(min(1, next))
        }
    }

    @objc private func tapArranged() { actions.onArranged() }

    @objc private func hold(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, drag == nil else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        actions.onHold()
    }

    /// The words grow from the middle of the pane under two fingers. Their lines break again once the fingers lift.
    @objc private func pinch(_ recognizer: UIPinchGestureRecognizer) {
        guard let state else { return }
        switch recognizer.state {
        case .began:
            let caught = catchPieces()
            pinched = (caught, state.geometry.sidewaysLayout.lyricsSize)
            setMoving(true)
            place(caught, cornerSpring: nil)
            fadeNames(caught)
        case .changed:
            guard let pinched else { return }
            let scale = pinchedSize(recognizer.scale) / pinched.size
            var shown = pinched.placement
            shown.lyricsScale *= scale
            place(shown, cornerSpring: nil)
            move(
                lyricsSurface,
                to: CGPoint(
                    x: shown.pane.minX - NowPlayingStageGeometry.lyricsLeading * shown.lyricsScale,
                    y: shown.pane.minY + shown.pane.height * 0.4 * (1 - scale)), scale: shown.lyricsScale)
        case .ended, .cancelled, .failed:
            guard pinched != nil else { return }
            let size = pinchedSize(recognizer.state == .ended ? recognizer.scale : 1)
            pinched = nil
            hasMissedUpdate = false
            var new = state
            new.geometry.sidewaysLayout.lyricsSize = size
            self.state = new
            layOut(new, growingOnly: false)
            settle()
            applyPane(new)
            refreshInteraction()
            actions.onLyricsSize(size)
        default: break
        }
    }

    private func pinchedSize(_ scale: CGFloat) -> CGFloat {
        let sizes = NowPlayingSidewaysSettings.lyricsSizes
        let size = min(sizes.upperBound, max(sizes.lowerBound, (pinched?.size ?? 1) * scale))
        return (size * 100).rounded() / 100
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
        let side = (state?.geometry.coverSide ?? 360) * coverLayer.transform.m11
        shown.cover = CGRect(origin: coverLayer.position, size: CGSize(width: side, height: side))
        if let state { shown.coverRadius = state.geometry.coverRadius(at: side) }
        func caught(_ place: NowPlayingStageNamePlace, _ layer: CALayer) -> NowPlayingStageNamePlace {
            NowPlayingStageNamePlace(
                frame: CGRect(origin: layer.position, size: place.frame.size), scale: layer.transform.m11,
                opacity: CGFloat(layer.opacity))
        }
        func caught(_ row: NowPlayingStageRow, _ place: NowPlayingStageRowPlace) -> NowPlayingStageRowPlace {
            var caught = row.shown ?? place
            caught.opacity = CGFloat(row.surface.layer.presentation()?.opacity ?? Float(caught.opacity))
            return caught
        }
        // The row's place is where its buttons are, the other way round from `placeRest`.
        shown.name.origin = CGPoint(
            x: buttonsLayer.position.x + Self.buttonsSize.width - 9 - shown.name.width,
            y: buttonsLayer.position.y + (Self.buttonsSize.height - shown.name.height) / 2)
        shown.nameBelow = caught(shown.nameBelow, belowLayer)
        shown.nameBeside = caught(shown.nameBeside, besideLayer)
        shown.actionsOpacity = CGFloat(buttonsLayer.opacity)
        shown.lyricsScale = lyricsLayer.transform.m11
        shown.pane = maskFrame.insetBy(dx: NowPlayingStageGeometry.lyricsLeading, dy: 0)
        shown.controls = caught(controls, shown.controls)
        shown.smallButtons = caught(smallButtons, shown.smallButtons)
        if shown.divider != nil { shown.divider = divider.layer.presentation()?.position.x }
        if let glass = shown.bar, let position = bar.layer.presentation()?.position {
            shown.barDrop = position.y - glass.minY
        }
        return shown
    }

    #if DEBUG
    static weak var debugCurrent: NowPlayingStageController?

    /// Drags played as a finger would make them. The ones that are caught begin before the last one has come to rest.
    enum DebugDrag: String, CaseIterable {
        case turn = "cover turned over"
        case turnCaught = "cover caught while it turns"
        case turnBack = "cover let go short of a turn"
        case pullUp = "pulled up to full lyrics"
        case pullDownCaught = "pulled down and caught"
        case pullDown = "pulled down to the cover"
        case pullLeft = "pulled left to full lyrics"
        case pullRight = "pulled right to the cover"
        case lineIn = "line dragged in"
        case lineOut = "line dragged out"
        case lineAway = "line dragged until the cover is gone"
        case lineBack = "line brings the cover back"
        case barAway = "bar swiped away"
        case barCaught = "bar swiped away, caught and let go"
    }

    /// The "…" button beside the song's name, opened and closed as by a tap.
    private var debugMenuButton: UIButton? {
        var views: [UIView] = [buttons.view]
        while let view = views.popLast() {
            if let button = view as? UIButton, button.showsMenuAsPrimaryAction { return button }
            views += view.subviews
        }
        return nil
    }

    func debugOpenMenu() -> Bool {
        debugMenuButton?.performPrimaryAction()
        return debugMenuButton != nil
    }

    func debugCloseMenu() { debugMenuButton?.contextMenuInteraction?.dismissMenu() }

    func debugPlay(_ step: DebugDrag) async throws {
        func drag(
            _ zone: Zone, to end: CGFloat, frames: Int = 34, velocity: CGFloat = 0, rests: Bool = true
        ) async throws {
            beginDrag(zone)
            for frame in 1...frames {
                moveDrag(end * (1 - pow(1 - CGFloat(frame) / CGFloat(frames), 2)))
                try await Task.sleep(for: .milliseconds(16))
            }
            endDrag(end, velocity: velocity)
            try await Task.sleep(for: .milliseconds(rests ? 1100 : 160))
        }
        switch step {
        case .turn: try await drag(.turn, to: 150)
        case .turnCaught:
            try await drag(.turn, to: 150, rests: false)
            try await drag(.turn, to: 150)
        case .turnBack: try await drag(.turn, to: -40)
        case .pullUp: try await drag(.pull(isUpright: true), to: -190, velocity: -600)
        case .pullDownCaught:
            try await drag(.pull(isUpright: true), to: 190, rests: false)
            try await drag(.pull(isUpright: true), to: -190)
        case .pullDown: try await drag(.pull(isUpright: true), to: 190, velocity: 600)
        case .pullLeft: try await drag(.pull(isUpright: false), to: -170)
        case .pullRight: try await drag(.pull(isUpright: false), to: 170)
        case .lineIn: try await drag(.divide, to: -120)
        case .lineOut: try await drag(.divide, to: 120)
        case .lineAway: try await drag(.divide, to: -330)
        case .lineBack: try await drag(.divide, to: 330)
        case .barAway: try await drag(.bar, to: 90, frames: 12, velocity: 700)
        case .barCaught:
            try await drag(.bar, to: 30, frames: 12, rests: false)
            try await drag(.bar, to: 90, frames: 12, velocity: 700)
        }
    }

    /// `-SongbirdDebugStageDrags`: all of them, again and again, to film the motion on a simulator.
    private func debugPlayAll() async {
        while !Task.isCancelled {
            guard (try? await Task.sleep(for: .milliseconds(1500))) != nil else { return }
            for step in DebugDrag.allCases {
                let isLine = [.lineIn, .lineOut, .lineAway, .lineBack].contains(step)
                let isBar = [.barAway, .barCaught].contains(step)
                guard let state, !isLine || state.geometry.isSideways, !isBar || !state.geometry.isSideways else {
                    continue
                }
                guard (try? await debugPlay(step)) != nil else { return }
            }
        }
    }
    #endif
}

/// The glass under the buttons of the upright page, with a handle on top. The rows lie over it as pieces of their own,
/// so nothing of them is blurred.
@MainActor
private final class NowPlayingStageBarView: UIView {
    private let glass = UIVisualEffectView(effect: nil)
    private let handle = UIView()
    private(set) var isShown = false
    var color = UIColor.white {
        didSet {
            guard color != oldValue else { return }
            handle.backgroundColor = color.withAlphaComponent(0.42)
            if isShown { glass.effect = effect }
        }
    }

    private var effect: UIGlassEffect {
        let effect = UIGlassEffect(style: .regular)
        effect.tintColor = color.withAlphaComponent(0.06)
        return effect
    }

    init() {
        super.init(frame: .zero)
        layer.anchorPoint = .zero
        // A finger on it is the page's.
        isUserInteractionEnabled = false
        glass.cornerConfiguration = .corners(radius: .fixed(SongbirdRadius.panel))
        addSubview(glass)
        handle.backgroundColor = color.withAlphaComponent(0.42)
        handle.layer.cornerRadius = 2
        handle.alpha = 0
        addSubview(handle)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        handle.frame = CGRect(x: bounds.midX - 18, y: 7, width: 36, height: 4)
    }

    /// Glass can't fade: at half strength it stops showing what lies behind it. It takes its material on and off.
    func show(_ shows: Bool, animated: Bool) {
        guard shows != isShown else { return }
        isShown = shows
        let change = {
            self.glass.effect = shows ? self.effect : nil
            self.handle.alpha = shows ? 1 : 0
        }
        guard animated else { return UIView.performWithoutAnimation(change) }
        let options: UIView.AnimationOptions = [.allowUserInteraction, .beginFromCurrentState]
        guard shows else { return UIView.animate(withDuration: 0.1, delay: 0, options: options, animations: change) }
        // Making the glass takes a few milliseconds. The page has just turned and has its busiest frame now, so it is
        // made when it is due rather than ahead with a delay.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self, isShown else { return }
            UIView.animate(withDuration: 0.24, delay: 0, options: options, animations: change)
        }
    }
}

/// The line between the cover and the lyrics of a phone on its side: a short bar in a wider place for the finger.
@MainActor
private final class NowPlayingStageDividerView: UIView {
    static let height: CGFloat = 150
    private let bar = UIView()
    var onAccessibilityAdjust: (Bool) -> Void = { _ in }
    var isHeld = false {
        didSet {
            guard isHeld != oldValue else { return }
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.bar.alpha = self.isHeld ? 1 : Self.quiet
                self.bar.transform = self.isHeld ? CGAffineTransform(scaleX: 1.5, y: 1.15) : .identity
            }
        }
    }
    /// How faint the line is until a finger holds it.
    fileprivate static let quiet: CGFloat = 0.34

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 40, height: Self.height))
        bar.frame = CGRect(x: 18, y: Self.height / 2 - 23, width: 4, height: 46)
        bar.backgroundColor = .white
        bar.alpha = Self.quiet
        bar.layer.cornerRadius = 2
        addSubview(bar)
        accessibilityLabel = String(localized: "Cover size")
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func accessibilityIncrement() { onAccessibilityAdjust(true) }
    override func accessibilityDecrement() { onAccessibilityAdjust(false) }
}

/// Shows the pane down to its lower edge, where the lyrics or rows fade out. Its two parts are views, so UIKit's
/// springs move them with everything else.
@MainActor
private final class NowPlayingPaneMask: UIView {
    private let solid = UIView()
    private let fade = NowPlayingFadeView()
    var fades = true {
        didSet { if fades != oldValue { fade.fades = fades } }
    }

    init() {
        super.init(frame: .zero)
        solid.backgroundColor = .black
        addSubview(solid)
        addSubview(fade)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func place(_ rect: CGRect) {
        let fadeHeight = NowPlayingStageGeometry.paneFade(rect.height)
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
        show()
    }

    var fades = true {
        didSet { show() }
    }

    private func show() {
        (layer as? CAGradientLayer)?.colors = [
            UIColor.black.cgColor, (fades ? UIColor.clear : UIColor.black).cgColor,
        ]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// The page's drag. The cover and the name have a drag of their own, which closes the player after a swipe down. It
/// starts in the same moment as this one and, where it was first, a pull up or a swipe to another song did nothing.
@MainActor
private final class NowPlayingStagePan: UIPanGestureRecognizer {
    /// Whether this drag goes on although one in that view has begun.
    var outranks: (UIView) -> Bool = { _ in false }

    override func canBePrevented(by other: UIGestureRecognizer) -> Bool {
        // The liner notes on the cover's back scroll under a finger that began to.
        guard let view = other.view, !(view is UIScrollView), outranks(view) else {
            return super.canBePrevented(by: other)
        }
        return false
    }
}

/// A row of buttons. An iPad's bar is as wide as the page, and leaves the pieces lying in it their touches.
@MainActor
private final class NowPlayingStageRowView: UIView {
    var takesTouch: ((CGPoint) -> Bool)?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) && takesTouch?(point) != false
    }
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
