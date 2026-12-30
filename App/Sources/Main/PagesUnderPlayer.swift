import Observation
import SwiftUI
import UIKit

/// Whether the player hides the tabs' pages completely: from the end of its opening until it begins to close. The
/// pages stay alive under it, and turning the device laid them all out again unseen, in the same moment the player
/// itself has the most to do. While they are hidden they keep the layout they had (`keepsLayoutUnderPlayer`).
///
/// `NowPlayingPresence` can't say this: it follows the player's binding, which is set before the opening animation has
/// covered anything, and which a pull-down that may still be let go has no reason to change. One for each window,
/// since each has a player of its own.
@MainActor
@Observable
final class PagesUnderPlayer {
    private(set) var areHidden = false

    func hide() {
        // `-SongbirdDebugSkip pageHold` lets the pages follow every turn, for comparing.
        guard !areHidden, !NowPlayingDebugSkip.skips("pageHold") else { return }
        areHidden = true
        #if DEBUG
        DebugHitchProbe.note("pages hidden")
        #endif
    }

    func reveal() {
        guard areHidden else { return }
        // In one step, whatever animation the player closes with: eased, a page would slide into its new layout in
        // plain sight.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { areHidden = false }
        #if DEBUG
        DebugHitchProbe.note("pages revealed")
        #endif
    }
}

/// Something the open player hides. It is drawn again only when `value` has changed, and under the player it takes a
/// new one a moment late: a song's change is the busiest moment the player has, and this was drawn in it unseen. It
/// has the latest value again as the player begins to close.
struct KeptUnderPlayer<Value: Equatable, Content: View>: View {
    let value: Value
    @ViewBuilder let content: @MainActor (Value) -> Content
    @Environment(PagesUnderPlayer.self) private var pages: PagesUnderPlayer?
    @State private var kept: Value?

    /// The player's own work for a new song, its picture and its lyrics included, is mostly done by then.
    private nonisolated static var pause: Duration { .milliseconds(800) }

    private struct Moment: Equatable {
        let value: Value
        let isHidden: Bool
    }

    var body: some View {
        // `-SongbirdDebugSkip underHold` hands every value on at once, for comparing.
        let isHidden = pages?.areHidden == true && !NowPlayingDebugSkip.skips("underHold")
        KeptPiece(value: isHidden ? kept ?? value : value, content: content)
            .equatable()
            .task(id: Moment(value: value, isHidden: isHidden)) {
                guard isHidden else {
                    kept = nil
                    return
                }
                if kept != nil {
                    do { try await Task.sleep(for: Self.pause) } catch { return }
                }
                kept = value
            }
    }
}

private struct KeptPiece<Value: Equatable, Content: View>: View, Equatable {
    /// SwiftUI compares views on the main thread.
    nonisolated(unsafe) let value: Value
    @ViewBuilder let content: @MainActor (Value) -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }

    var body: some View { content(value) }
}

/// Placed in the player's cover, tells the pages under it when they are hidden. UIKit's own callbacks, because they
/// come at the start of a pull-down too, before the page behind shows, and again when the pull is let go and the
/// player stays. Another screen over the player counts as closing: the pages then catch up once, unseen.
struct PlayerCoverWatch: UIViewControllerRepresentable {
    let pages: PagesUnderPlayer

    func makeUIViewController(context: Context) -> PlayerCoverWatchController {
        PlayerCoverWatchController(pages: pages)
    }

    func updateUIViewController(_ controller: PlayerCoverWatchController, context: Context) {}

    /// A player taken away without closing must not leave the pages in an old layout for good.
    static func dismantleUIViewController(_ controller: PlayerCoverWatchController, coordinator: ()) {
        controller.pages.reveal()
    }
}

final class PlayerCoverWatchController: UIViewController {
    let pages: PagesUnderPlayer

    init(pages: PagesUnderPlayer) {
        self.pages = pages
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) isn't used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pages.hide()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pages.reveal()
    }
}

extension View {
    /// Keeps a page's size and its choice of layout while the player hides it, so a turn of the phone changes only the
    /// room its bars take. It has the window's own again, in one step, as the player begins to close.
    func keepsLayoutUnderPlayer() -> some View {
        modifier(KeptLayoutUnderPlayer())
    }
}

/// Keeps the tab view's own size as well while the player hides it: its tab bar, the navigation bars of its pages and
/// the mini player were laid out for every turn too. Beyond the safe area, since the tab view fills the window and
/// what the safe area leaves of it changes with each turn.
struct KeptTabsUnderPlayer: ViewModifier {
    @MainActor
    private final class Room {
        var size = CGSize.zero
    }

    let pages: PagesUnderPlayer
    @State private var room = Room()
    @State private var kept: CGSize?

    func body(content: Content) -> some View {
        let kept = pages.areHidden ? kept : nil
        return
            content
            .frame(width: kept?.width, height: kept?.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                room.size = $0
            }
            // Not the keyboard's: the pages make room for it as before.
            .ignoresSafeArea(.container)
            .onChange(of: pages.areHidden) {
                // `-SongbirdDebugSkip tabHold` lets the bars follow every turn, for comparing.
                self.kept =
                    pages.areHidden && room.size.width > 0 && room.size.height > 0
                        && !NowPlayingDebugSkip.skips("tabHold") ? room.size : nil
            }
    }
}

private struct KeptLayoutUnderPlayer: ViewModifier {
    private struct PageLayout {
        let size: CGSize
        let shape: PhonePageShape
    }

    /// The room the page has, noted without redrawing anything.
    @MainActor
    private final class Room {
        var size = CGSize.zero
    }

    @Environment(PagesUnderPlayer.self) private var pages: PagesUnderPlayer?
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @State private var room = Room()
    @State private var kept: PageLayout?

    private var shape: PhonePageShape { isPhoneLandscape ? .sideways : .upright }

    func body(content: Content) -> some View {
        let isHidden = pages?.areHidden == true
        let kept = isHidden ? kept : nil
        content
            // Always set, so hiding and showing a page in the same orientation changes nothing in it.
            .environment(\.phonePageShape, kept?.shape ?? shape)
            .frame(width: kept?.size.width, height: kept?.size.height)
            // The kept size sits at the top of the window's, where the page's bars are.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: kept == nil ? .center : .top)
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                room.size = $0
            }
            .onChange(of: isHidden) {
                // A page without a size hasn't been on screen: it has no layout to keep.
                self.kept =
                    isHidden && room.size.width > 0 && room.size.height > 0
                    ? PageLayout(size: room.size, shape: shape) : nil
            }
    }
}
