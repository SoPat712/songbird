import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The add notices of the whole app. One board, whichever screen draws it: with a board each, a problem tapped away
/// in Now Playing was still on the page under it.
@MainActor
@Observable
final class AdditionNoticeCenter {
    static let shared = AdditionNoticeCenter()

    private(set) var board = AdditionNoticeBoard()

    /// Takes what is new in the store's words.
    func follow(_ updates: [AllstarrAdditionUpdate], since before: [AllstarrAdditionUpdate]) {
        let shown = board.shown
        board.follow(updates, since: before)
        announce(since: shown)
    }

    func show(_ update: AllstarrAdditionUpdate) {
        let before = board.shown
        board.receive(update)
        announce(since: before)
    }

    /// An add the server refused, when the screen that sent it is gone or can't show an alert.
    func showFailure(itemId: String, title: String, unit: AllstarrLibraryUnit, message: String) {
        show(
            AllstarrAdditionUpdate(
                id: UUID().uuidString, itemId: itemId, state: .failed, reason: message,
                steps: AllstarrAdditionSteps(title: title, unit: unit)
            ))
    }

    func tap() -> AdditionNoticeBoard.Shown? {
        let before = board.shown
        let tapped = board.tap()
        announce(since: before)
        return tapped
    }

    func leave(_ timed: AdditionNoticeBoard.Shown) {
        let before = board.shown
        board.leave(timed)
        announce(since: before)
    }

    /// VoiceOver hears how an add ended; its steps are left for the listener to look for.
    private func announce(since before: AdditionNoticeBoard.Shown?) {
        guard let shown = board.shown, shown != before, shown.notice.isResult else { return }
        AccessibilityNotification.Announcement(
            [shown.notice.title, shown.notice.detail].compactMap { $0 }.joined(separator: ". ")
        ).post()
    }
}

/// The glass pill under the toolbar that says what a library add is doing and how it ended, and what the player
/// did by itself (it moved on to the music on this iPhone when the connection didn't come back).
struct AdditionNoticeOverlay: ViewModifier {
    let updates: [AllstarrAdditionUpdate]
    var playback: PlayerController.PlaybackNotice?
    private var center: AdditionNoticeCenter { .shared }
    /// The player's notice on screen; it leaves by itself, or at a tap.
    @State private var playbackShown: PlayerController.PlaybackNotice?
    @Environment(\.isPadDevice) private var isPadDevice
    @State private var details: LibraryTrack?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The toolbar's height and a little air: the pill sits under the page's title and the profile button, not
    /// over them.
    private static let toolbarClearance: CGFloat = 52

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if let shown = center.board.shown {
                        AdditionNoticePill(notice: shown.notice) { tapped() }
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if let playbackShown {
                        AdditionNoticePill(notice: notice(for: playbackShown)) { self.playbackShown = nil }
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, Self.toolbarClearance)
            }
            .animation(reduceMotion ? nil : SongbirdMotion.list, value: center.board.shown)
            .animation(reduceMotion ? nil : SongbirdMotion.list, value: playbackShown)
            .onChange(of: updates) { before, updates in center.follow(updates, since: before) }
            .onChange(of: playback) { if let playback { playbackShown = playback } }
            .task(id: playbackShown) {
                guard let shown = playbackShown else { return }
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                if playbackShown == shown { playbackShown = nil }
            }
            .task(id: center.board.shown) {
                // A result goes by itself; a problem waits for a tap. An add that stops sending word (the app was
                // away, the connection dropped) doesn't sit there for good either.
                guard let shown = center.board.shown else { return }
                let stay: Duration
                switch shown.notice.kind {
                case .done: stay = .seconds(4)
                case .working: stay = .seconds(90)
                case .note: stay = .seconds(6)
                case .problem: return
                }
                do { try await Task.sleep(for: stay) } catch { return }
                center.leave(shown)
            }
            .sheet(item: $details) { SongDetailsSheet(song: $0) }
            #if DEBUG
        .task {
            // `-SongbirdDebugAdditionNotice`: a made-up add walks through its steps and a second one is held,
            // to look at the pill with no server.
            guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugAdditionNotice") else { return }
            func word(
                _ state: AllstarrLibraryState.State, _ step: AllstarrAdditionSteps.Step?, _ done: Int,
                id: String = "debug-1", title: String = "Paper Moons", libraryItemId: String? = nil,
                reason: String? = nil
            ) -> AllstarrAdditionUpdate {
                AllstarrAdditionUpdate(
                    id: id, itemId: "ext-debug", state: state, libraryItemId: libraryItemId, reason: reason,
                    steps: AllstarrAdditionSteps(
                        title: title, artist: "The Tin Lanterns", step: step, stepsDone: done, stepsTotal: 8,
                        unit: .song)
                )
            }
            let script: [(Double, AllstarrAdditionUpdate)] = [
                (3, word(.adding, .fetching, 0)), (3, word(.adding, .checking, 1)), (3, word(.adding, .tagging, 4)),
                (3, word(.added, .scanning, 7)), (6, word(.added, nil, 8, libraryItemId: "debug-library")),
                (
                    60,
                    word(
                        .needsLook, nil, 1, id: "debug-2", title: "Glass Harbor",
                        reason: "The audio looks upsampled from a smaller file, so nothing was added.")
                ),
            ]
            try? await Task.sleep(for: .seconds(4))
            // With the player's own notice beside the add's, to see the two together.
            playbackShown = PlayerController.PlaybackNotice(kind: .playingOnFromThePhone)
            for (stay, update) in script {
                center.show(update)
                do { try await Task.sleep(for: .seconds(stay)) } catch { return }
            }
        }
            #endif
    }

    private func notice(for playback: PlayerController.PlaybackNotice) -> AdditionNotice {
        switch playback.kind {
        case .playingOnFromThePhone:
            AdditionNotice(
                kind: .note(symbol: "wifi.slash"), title: String(localized: "No connection"),
                detail: isPadDevice
                    ? String(localized: "Playing what's on this iPad")
                    : String(localized: "Playing what's on this iPhone")
            )
        case .smallerOnAWeakLine:
            AdditionNotice(
                kind: .note(symbol: "wifi.exclamationmark"), title: String(localized: "Weak connection"),
                detail: String(localized: "Playing at lower quality for now")
            )
        case .skipped(let title):
            AdditionNotice(
                kind: .note(symbol: "forward.end"), title: String(localized: "Couldn't play \(title)"),
                detail: String(localized: "Skipped to the next song")
            )
        case .skippedDamagedPart:
            AdditionNotice(
                kind: .note(symbol: "waveform.slash"), title: String(localized: "Damaged file"),
                detail: String(localized: "Skipped a part that can't be played")
            )
        }
    }

    private func tapped() {
        // The tap puts this notice away; the add's next step brings the pill back.
        guard let shown = center.tap() else { return }
        // A song's details say the rest. While it is on its way there is nothing more to say yet, and an album
        // has no details sheet.
        if case .working = shown.notice.kind { return }
        if shown.update.steps.unit != .album { openDetails(shown.update) }
    }

    /// Details open only for a song the library holds. Before the library has it (still being scanned in, or the
    /// add stopped) the add knows only the service's id, which the library's item route can never load: the tap
    /// showed "Couldn't load song details". The update that names the library's copy brings the pill back.
    private func openDetails(_ update: AllstarrAdditionUpdate) {
        guard let libraryItemId = update.libraryItemId, !libraryItemId.isEmpty else { return }
        let track = PlayableTrack(id: libraryItemId, title: update.steps.title ?? "", artist: update.steps.artist ?? "")
        details = LibraryTrack(track: track)
    }
}

private struct AdditionNoticePill: View {
    let notice: AdditionNotice
    let tap: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Why something went wrong is said whole, as a tap puts the notice away and it is written nowhere else.
    private var detailLines: Int {
        if notice.kind == .problem { return dynamicTypeSize.isAccessibilitySize ? 8 : 5 }
        return dynamicTypeSize.isAccessibilitySize ? 5 : 2
    }

    /// Round at both ends, until large text or a problem's reason makes the pill tall enough for a round end to cut
    /// into its words.
    private var shape: AnyShape {
        dynamicTypeSize.isAccessibilitySize || notice.kind == .problem
            ? AnyShape(.rect(cornerRadius: SongbirdRadius.cardLarge)) : AnyShape(.capsule)
    }

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 10) {
                icon
                    .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(notice.title)
                        .font(.subheadline.weight(.semibold))
                        // A long name gives way in the middle: how the add went stands at the end.
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = notice.detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(detailLines)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            // As wide as its words, and round at both ends; the trailing edge keeps a second line off the curve.
            .padding(.leading, 14)
            .padding(.trailing, 22)
            .padding(.vertical, 9)
            .frame(minHeight: 50)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        // A light tint towards the page keeps the words readable over whatever scrolls under the pill; untinted,
        // the page's own words showed through them.
        .glassEffect(.regular.tint(Color(.secondarySystemBackground).opacity(0.45)).interactive(), in: shape)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var icon: some View {
        switch notice.kind {
        case .working(let progress):
            if let progress {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .tint(SongbirdColor.accent)
            } else {
                LoadingDots(size: .small)
            }
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(SongbirdColor.accent)
        case .problem:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
        case .note(let symbol):
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }
}

extension View {
    /// Shows the notice of a library add at the top of the screen.
    func additionNotice(
        _ updates: [AllstarrAdditionUpdate], playback: PlayerController.PlaybackNotice? = nil
    ) -> some View {
        modifier(AdditionNoticeOverlay(updates: updates, playback: playback))
    }

    /// Shows the same notices on a sheet, which covers the ones on the screen under it. That screen goes on taking
    /// in the store's updates; the board is shared, so a notice put away in one place is gone from both.
    func additionNoticeInSheet() -> some View {
        additionNotice([])
    }
}
