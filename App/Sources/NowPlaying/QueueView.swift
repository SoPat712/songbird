import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The queue's history, listener additions, remaining context and Autoplay songs. It opens on the
/// upcoming songs; history sits above them, reached by scrolling up.
struct QueueView: View {
    var palette: ArtworkPalette?
    /// Whether the queue pane is on screen; it can be mounted before it slides in.
    var isPresented = true
    var presentation: QueuePresentation? = nil
    var showsNextCard = false
    @Environment(PlayerController.self) private var player

    var body: some View {
        let _ = DebugBodyCount.tick("QueueView")
        QueueContent(
            queue: player.queue,
            isLoadingAutoplay: player.isLoadingAutoplay,
            isPresented: isPresented,
            color: palette?.primaryText ?? .white,
            background: palette?.background ?? ArtworkPalette.nowPlayingFallback.background,
            onJump: player.jump,
            onRemove: { player.remove($0) },
            onMove: { player.move(entryID: $0, to: $1, at: $2) },
            onClear: player.clear,
            onShuffle: player.setShuffle,
            onRepeat: player.setRepeat,
            onAutoplay: player.setAutoplay,
            onRenewAutoplay: player.renewAutoplay,
            earlierQueues: player.earlierQueues, onBringBack: player.bringBack,
            presentation: presentation, showsNextCard: showsNextCard
        )
    }
}

struct QueueContent: View {
    let queue: PlayQueue
    var isLoadingAutoplay = false
    var isPresented = true
    let color: Color
    let background: Color
    let onJump: @MainActor (UUID) -> Void
    let onRemove: @MainActor (UUID) -> Void
    let onMove: @MainActor (UUID, PlayQueue.Section, Int) -> Void
    let onClear: @MainActor (PlayQueue.Section) -> Void
    let onShuffle: @MainActor (Bool) -> Void
    let onRepeat: @MainActor (RepeatMode) -> Void
    let onAutoplay: @MainActor (Bool) -> Void
    var onRenewAutoplay: @MainActor () -> Void = {}
    var earlierQueues: [EarlierQueue] = []
    var onBringBack: @MainActor (EarlierQueue.ID) -> Void = { _ in }
    var presentation: QueuePresentation? = nil
    var showsNextCard = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var localPresentation = QueuePresentation()

    private var displayed: PlayQueue { state.queue ?? queue }
    private var state: QueuePresentation { presentation ?? localPresentation }

    var body: some View {
        VStack(spacing: showsNextCard ? 0 : 12) {
            if !showsNextCard {
                QueueButtons(
                    queue: queue, color: color,
                    onShuffle: onShuffle, onRepeat: onRepeat, onAutoplay: onAutoplay,
                    onRenewAutoplay: onRenewAutoplay,
                    earlierQueues: earlierQueues, onBringBack: onBringBack,
                    isLoadingAutoplay: state.isLoadingAutoplay && displayed.isAutoplayOn && isPresented
                )
                .padding(.horizontal, 20)
            }
            QueueCollectionView(
                queue: displayed, decision: state.decision, animatesList: state.animatesList,
                autoplayRows: accounts?.musicFeatures.showsRadio == false ? [] : displayed.autoplay,
                showsAutoplay: displayed.isAutoplayOn && accounts?.musicFeatures.showsRadio != false,
                isLoadingAutoplay: state.isLoadingAutoplay && displayed.isAutoplayOn && isPresented,
                reducesMotion: state.reducesMotion,
                isPresented: isPresented, color: color, background: background, onJump: onJump,
                onRemove: { remove([$0]) }, onMove: move, onClear: clear,
                showsNextCard: showsNextCard,
                onShuffle: onShuffle, onRepeat: onRepeat, onAutoplay: onAutoplay,
                onRenewAutoplay: onRenewAutoplay,
                earlierQueues: earlierQueues, onBringBack: onBringBack
            )
        }
        .onChange(of: queue, initial: true) { updatePresentation() }
        .onChange(of: isLoadingAutoplay) { updatePresentation() }
        .onChange(of: isPresented) { updatePresentation() }
        .onChange(of: reduceMotion) { updatePresentation() }
    }

    private func updatePresentation() {
        if presentation == nil {
            localPresentation.update(
                queue, isLoadingAutoplay: isLoadingAutoplay, isPresented: isPresented, reduceMotion: reduceMotion
            )
        }
    }

    private func clear(_ section: PlayQueue.Section) {
        var next = displayed
        next.clear(section)
        state.update(next, isPresented: isPresented, reduceMotion: reduceMotion)
        onClear(section)
    }

    private func move(_ moves: [QueueListOrder.Move]) {
        // The native drop must update the presentation before the player's next publication.
        var next = displayed
        for move in moves { next.move(move.entryID, to: move.section, at: move.index) }
        state.update(next, isPresented: isPresented, reduceMotion: reduceMotion)
        for move in moves { onMove(move.entryID, move.section, move.index) }
    }

    private func remove(_ entryIDs: [UUID]) {
        var next = displayed
        next.remove(Set(entryIDs))
        state.update(next, isPresented: isPresented, reduceMotion: reduceMotion)
        for entryID in entryIDs { onRemove(entryID) }
    }
}

extension PlayQueue {
    /// What a section's Clear does; Autoplay has its own switch instead.
    mutating func clear(_ section: Section) {
        switch section {
        case .playingNext: clearPlayingNext()
        case .continuePlaying: clearContinuePlaying()
        case .autoplay: break
        }
    }
}

/// Keeps playback changes in one animation transaction shared by the header and the list.
@MainActor
@Observable
final class QueuePresentation {
    static let spring: Animation = SongbirdMotion.large

    private(set) var queue: PlayQueue?
    private(set) var decision = QueueTransitionDecision.crossfade
    private(set) var animatesList = true
    private(set) var reducesMotion = false
    /// Whether Autoplay's placeholders show. It changes in the same step as the queue: read from the player beside
    /// an older queue, the placeholders left a moment before the songs came, and the Autoplay row went with them
    /// and came back.
    private(set) var isLoadingAutoplay = false
    /// Set as a sideways swipe brings a song in: its title has already arrived with the finger, so the header's own
    /// slide is skipped for that one change.
    @ObservationIgnored var arrivesBySwipe = false
    private(set) var headerArrivedBySwipe = false

    @ObservationIgnored private var hasBegun = false
    @ObservationIgnored private weak var player: PlayerController?

    /// Which way the playing song's name moves for a skip. Away from the list its page shows the player's own queue,
    /// a moment ahead of this copy: until the copy follows, the two tell the way.
    var headerDirection: QueueTransitionDecision.Direction {
        guard let next = player?.queue, let queue, queue.current?.id != next.current?.id else {
            return decision.direction
        }
        return QueueTransitionDecision(from: queue, to: next).direction
    }

    /// Takes over the queue as the page is first drawn, once. Left to the first `update`, which comes as the page
    /// appears, it drew the whole player a second time before its first frame.
    func begin(with player: PlayerController, reduceMotion: Bool) {
        guard !hasBegun else { return }
        hasBegun = true
        self.player = player
        reducesMotion = reduceMotion
        animatesList = false
        queue = player.queue
        isLoadingAutoplay = player.isLoadingAutoplay
    }

    /// A drop, a removal and Clear change only the queue and leave `isLoadingAutoplay` out.
    func update(_ next: PlayQueue, isLoadingAutoplay: Bool? = nil, isPresented: Bool, reduceMotion: Bool) {
        let loading = isLoadingAutoplay ?? self.isLoadingAutoplay
        let swiped = arrivesBySwipe
        arrivesBySwipe = false
        // As `begin` left it: setting it all again would draw the page again for nothing.
        if queue == next, reducesMotion == reduceMotion, self.isLoadingAutoplay == loading, !animatesList { return }
        guard let previous = queue, isPresented else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                // For the song's name, which moves without the list. The list itself changes in place.
                let direction = queue.map { QueueTransitionDecision(from: $0, to: next) } ?? .crossfade
                if queue?.current?.id != next.current?.id { decision = direction }
                headerArrivedBySwipe = swiped
                reducesMotion = reduceMotion
                animatesList = false
                queue = next
                self.isLoadingAutoplay = loading
            }
            return
        }
        guard previous != next || reducesMotion != reduceMotion || self.isLoadingAutoplay != loading else { return }
        let nextDecision = reduceMotion ? .crossfade : QueueTransitionDecision(from: previous, to: next)

        // No delayed song snapshot or cleanup: another skip retargets these same identities immediately.
        // Autoplay's songs arrive and leave in this one step as well, so the card, the Autoplay row and the songs
        // move together. They used to come and go a row at a time.
        withAnimation(Self.spring) {
            decision = nextDecision
            headerArrivedBySwipe = swiped
            reducesMotion = reduceMotion
            // The collection view uses fades for jumps and Reduce Motion.
            animatesList = true
            queue = next
            self.isLoadingAutoplay = loading
        }
    }
}

/// Queue controls use labeled pills in the roomy layout and circles beside the portrait list's heading.
struct QueueButtons: View {
    let queue: PlayQueue
    let color: Color
    let onShuffle: @MainActor (Bool) -> Void
    let onRepeat: @MainActor (RepeatMode) -> Void
    let onAutoplay: @MainActor (Bool) -> Void
    var onRenewAutoplay: @MainActor () -> Void = {}
    var earlierQueues: [EarlierQueue] = []
    var onBringBack: @MainActor (EarlierQueue.ID) -> Void = { _ in }
    var isLoadingAutoplay = false
    var compact = false
    /// No wider than their words, at the row's start: an iPad's row stretched them into bars.
    var hugsWords = false
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A button with its symbol and its longest word at three quarters of their size.
    @ScaledMetric(relativeTo: .footnote) private var wordedWidth: CGFloat = 80

    /// At accessibility sizes three words don't fit beside each other, and one above another they left no room for a
    /// single song below. There the symbols say it alone.
    private var showsWords: Bool { !dynamicTypeSize.isAccessibilitySize }
    private var showsAutoplay: Bool { accounts?.musicFeatures.showsRadio != false }

    /// What the row needs for the clock to fit in beside symbols and words. On the narrowest phones, and with the text
    /// one or two sizes up, the words stay and the symbols go. The width doesn't depend on which word Repeat shows, or
    /// the symbols would come and go with each tap on it.
    private var widthWithSymbols: CGFloat {
        guard !earlierQueues.isEmpty, !hugsWords, showsWords, !compact else { return 0 }
        return (showsAutoplay ? 3 : 2) * (wordedWidth + 8) + 44
    }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                buttons(showsSymbols: true)
                    .frame(idealWidth: widthWithSymbols, maxWidth: .infinity, alignment: .leading)
                if showsWords { buttons(showsSymbols: false) }
            }
        }
        .animation(reduceMotion ? SongbirdMotion.quickOut : SongbirdMotion.list, value: earlierQueues.isEmpty)
    }

    private func buttons(showsSymbols: Bool) -> some View {
        HStack(spacing: compact ? 0 : 8) {
            QueueControlButton(
                title: String(localized: "Shuffle"), symbol: "shuffle", selected: queue.isShuffled, color: color,
                compact: compact, hugsWords: hugsWords, showsSymbol: showsSymbols, showsWord: showsWords
            ) {
                onShuffle(!queue.isShuffled)
            }
            QueueControlButton(
                title: repeatTitle, symbol: queue.repeatMode == .one ? "repeat.1" : "repeat",
                selected: queue.repeatMode != .off, color: color, value: repeatValue, compact: compact,
                hugsWords: hugsWords, showsSymbol: showsSymbols, showsWord: showsWords
            ) { onRepeat(nextRepeatMode) }
            if showsAutoplay {
                QueueControlButton(
                    title: String(localized: "Autoplay"), symbol: "infinity", selected: queue.isAutoplayOn,
                    color: color, compact: compact, hugsWords: hugsWords, showsSymbol: showsSymbols,
                    showsWord: showsWords,
                    holdAction: onRenewAutoplay,
                    holdName: String(
                        localized: "New Autoplay Songs",
                        comment: "Replaces the songs Autoplay picked with new ones."),
                    isBusy: isLoadingAutoplay
                ) {
                    onAutoplay(!queue.isAutoplayOn)
                }
            }
            earlierQueuesButton
        }
    }

    @ViewBuilder
    private var earlierQueuesButton: some View {
        if !earlierQueues.isEmpty {
            EarlierQueuesButton(
                queues: earlierQueues, color: color, side: hugsWords ? 36 : 44, onBringBack: onBringBack)
        }
    }

    private var repeatTitle: String {
        switch queue.repeatMode {
        case .off: String(localized: "Repeat")
        case .all: String(localized: "Repeat All")
        case .one: String(localized: "Repeat One")
        }
    }

    private var repeatValue: String {
        switch queue.repeatMode {
        case .off: String(localized: "Off")
        case .all: String(localized: "Repeat All")
        case .one: String(localized: "Repeat One")
        }
    }

    private var nextRepeatMode: RepeatMode {
        switch queue.repeatMode {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

private struct QueueControlButton: View {
    let title: String
    let symbol: String
    let selected: Bool
    let color: Color
    var value: String? = nil
    var compact = false
    var hugsWords = false
    var showsSymbol = true
    var showsWord = true
    /// Touch and hold: a second action (Autoplay's new list). The tap that ends the hold does nothing more.
    var holdAction: (@MainActor () -> Void)? = nil
    var holdName: String? = nil
    /// What the button is for is under way: a bright piece runs round its sign until it is done.
    var isBusy = false
    let action: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presses = 0
    @State private var holds = 0
    @State private var heldDown = false

    var body: some View {
        Group {
            if compact { roundButton } else { button }
        }
        .foregroundStyle(color)
        .sensoryFeedback(.selection, trigger: presses)
        .accessibilityLabel(symbol == "repeat.1" || symbol == "repeat" ? String(localized: "Repeat") : title)
        .accessibilityValue(value ?? (selected ? String(localized: "On") : String(localized: "Off")))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                guard let holdAction else { return }
                heldDown = true
                holds += 1
                holdAction()
                // Should the button not report the release, a later tap still works.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3))
                    heldDown = false
                }
            }, including: holdAction == nil ? .subviews : .all
        )
        .sensoryFeedback(.impact(weight: .medium), trigger: holds)
        .accessibilityActions {
            if let holdAction, let holdName { Button(holdName) { holdAction() } }
        }
    }

    private func tap() {
        guard !heldDown else {
            heldDown = false
            return
        }
        withAnimation(reduceMotion ? SongbirdMotion.quickOut : SongbirdMotion.list) {
            presses += 1
            action()
        }
    }

    private var roundButton: some View {
        Button(action: tap) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .modifier(DrawsWhileBusy(isBusy: isBusy))
                .foregroundStyle(selected ? SongbirdColor.onAccent : color.opacity(0.85))
                .frame(width: 32, height: 32)
                .background(selected ? SongbirdColor.accent : .clear, in: .circle)
                .glassEffect(
                    .regular.tint(selected ? SongbirdColor.accent : color.opacity(0.13)).interactive(), in: .circle
                )
                .frame(width: 44, height: 44)
                .contentShape(.rect)
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
    }

    private var button: some View {
        Button(action: tap) {
            HStack(spacing: 6) {
                if showsSymbol {
                    Image(systemName: symbol)
                        .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                        .symbolEffect(.bounce, options: .speed(1.3), value: presses)
                        .modifier(DrawsWhileBusy(isBusy: isBusy))
                        .symbolEffectsRemoved(reduceMotion)
                        .accessibilityHidden(true)
                }
                // Three to a row, the word shrinks a little rather than break ("Auto-play" at the largest standard
                // size).
                if showsWord {
                    Text(title)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .font(.footnote.weight(selected ? .bold : .semibold))
            // Larger, Shuffle's symbol made its button higher than the others.
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
            .padding(.horizontal, hugsWords ? 16 : 4)
            .frame(maxWidth: hugsWords ? nil : .infinity, minHeight: hugsWords ? 36 : 44)
            .background(selected ? SongbirdColor.accent : .clear, in: .capsule)
            .glassEffect(
                .regular.tint(selected ? SongbirdColor.accent : color.opacity(0.14)).interactive(), in: .capsule
            )
            .frame(minHeight: 44)
            .contentShape(hugsWords ? AnyShape(.rect) : AnyShape(.capsule))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: hugsWords ? nil : .infinity)
    }
}

/// The infinity sign while the button's work goes on: a bright piece runs round its line, over and over, and at least
/// once round however soon the answer is there. With Reduce Motion the sign fades out and in instead.
private struct DrawsWhileBusy: ViewModifier {
    let isBusy: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isWanted = false
    /// When the first round began; nil while the sign rests.
    @State private var began: Date?
    @State private var isFaint = false

    func body(content: Content) -> some View {
        let runs = began != nil && !reduceMotion
        content
            .opacity(runs ? 0 : isFaint ? 0.35 : 1)
            .overlay {
                if let began, runs { RunningInfinity(began: began).transition(.opacity) }
            }
            .animation(.easeInOut(duration: reduceMotion ? 0.4 : 0.15), value: runs)
            .animation(.easeInOut(duration: 0.4), value: isFaint)
            .onChange(of: isBusy, initial: true) {
                isWanted = isBusy
                if isBusy, began == nil { began = .now }
            }
            .task(id: began) {
                guard began != nil else { return }
                repeat {
                    isFaint = reduceMotion
                    guard (try? await Task.sleep(for: .seconds(RunningInfinity.round / 2))) != nil else { return }
                    isFaint = false
                    guard (try? await Task.sleep(for: .seconds(RunningInfinity.round / 2))) != nil else { return }
                } while isWanted
                began = nil
            }
    }
}

/// The infinity sign as a faint line with a bright piece running along it, laid over the system's own sign: its line is
/// as thick and lies where the sign's does.
private struct RunningInfinity: View {
    let began: Date
    /// Seconds for once round.
    nonisolated static let round = 1.0

    var body: some View {
        TimelineView(.animation) { timeline in
            let place = timeline.date.timeIntervalSince(began) / Self.round
            Canvas { context, size in
                let line = Self.line(in: CGRect(origin: .zero, size: size))
                let style = StrokeStyle(lineWidth: size.height * 0.163, lineCap: .round, lineJoin: .round)
                var faint = context
                faint.opacity = 0.35
                faint.stroke(line, with: .foreground, style: style)
                let start = place - place.rounded(.down)
                let end = start + 0.34
                var piece = line.trimmedPath(from: start, to: min(1, end))
                if end > 1 { piece.addPath(line.trimmedPath(from: 0, to: end - 1)) }
                context.stroke(piece, with: .foreground, style: style)
            }
        }
        .accessibilityHidden(true)
    }

    /// Bernoulli's figure of eight, as high as the sign, begun at its middle.
    nonisolated private static func line(in sign: CGRect) -> Path {
        let room = sign.insetBy(dx: sign.height * 0.1875, dy: sign.height * 0.1875)
        return Path { path in
            path.addLines(
                (0...96).map { step in
                    let angle = Double(step) / 96 * 2 * .pi + .pi / 2
                    let shrink = 1 + sin(angle) * sin(angle)
                    return CGPoint(
                        x: room.midX + cos(angle) / shrink * room.width / 2,
                        y: room.midY + sin(angle) * cos(angle) / shrink / 0.35355 * room.height / 2)
                })
            path.closeSubpath()
        }
    }
}

/// The songs Autoplay picked step back while others are looked for in their place.
struct AutoplaySongFade: ViewModifier {
    let isPicked: Bool
    @Environment(PlayerController.self) private var player: PlayerController?

    func body(content: Content) -> some View {
        let stepsBack = isPicked && player?.isRenewingAutoplay == true
        content
            .opacity(stepsBack ? 0.35 : 1)
            .animation(.easeInOut(duration: 0.25), value: stepsBack)
    }
}

/// Only compositing changes during a song slide; the header and rows share the latest transaction.
struct QueueSongTransition: Transition {
    let presentation: QueuePresentation
    var entryID: UUID? = nil
    var isHeader = false
    /// Away from the list the name moves as it does under a swipe, and as the cover's page turns.
    var isSideways = false

    func body(content: Content, phase: TransitionPhase) -> some View {
        // A header whose song a swipe brought in changes in place: its lines are already where they belong.
        let swiped = isHeader && presentation.headerArrivedBySwipe
        return
            content
            .offset(x: isSideways ? sidewaysOffset(for: phase) : 0, y: swiped || isSideways ? 0 : offset(for: phase))
            .opacity(phase.isIdentity ? 1 : 0)
            .transaction { if swiped { $0.animation = nil } }
            .allowsHitTesting(phase.isIdentity)
            .accessibilityHidden(!phase.isIdentity)
    }

    private func sidewaysOffset(for phase: TransitionPhase) -> CGFloat {
        guard !phase.isIdentity, !presentation.reducesMotion else { return 0 }
        let way: CGFloat = phase == .willAppear ? 64 : -64
        return switch presentation.headerDirection {
        case .forward: way
        case .backward: -way
        case .crossfade: 0
        }
    }

    private func offset(for phase: TransitionPhase) -> CGFloat {
        guard !phase.isIdentity, !presentation.reducesMotion else { return 0 }
        switch presentation.decision.direction {
        case .forward:
            if isHeader { return phase == .willAppear ? 24 : -24 }
            return entryID == presentation.decision.rowID && phase == .didDisappear ? -24 : 0
        case .backward:
            if isHeader { return phase == .willAppear ? -24 : 24 }
            return entryID == presentation.decision.rowID && phase == .willAppear ? -24 : 0
        case .crossfade:
            return 0
        }
    }
}

/// Actions resolve against the current queue; only changed content or positions rebuild a row.
struct QueueSongRow: View, Equatable {
    let entry: QueueEntry
    let color: Color
    let onJump: @MainActor () -> Void
    var section: PlayQueue.Section? = nil
    var moveActions = QueueRowMoveActions()
    /// Touch and hold opens the standard song menu; off where its accounts, player and router aren't provided.
    var showsSongMenu = false
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.color == rhs.color && lhs.section == rhs.section
            && lhs.showsSongMenu == rhs.showsSongMenu
    }

    var body: some View {
        let song = LibraryTrack(track: entry.track)
        Group {
            if showsSongMenu {
                // The menu brings the row's facts and its Song Details action with it.
                button(song).songContextMenu(song, swipes: [])
            } else {
                button(song).modifier(SongRowFactsAccessibility(song: song, showsDetailsAction: true))
            }
        }
        .modifier(LovedSongMark(song: song))
        .modifier(moveActions)
    }

    private func button(_ song: LibraryTrack) -> some View {
        Button(action: onJump) {
            HStack(spacing: 12) {
                ArtworkImage(
                    url: entry.track.artworkURL, item: entry.track.coverItem, cornerRadius: SongbirdRadius.coverRow
                )
                .frame(width: 42, height: 42)
                .songCoverDownloadBadge(itemId: entry.track.id)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(MediaTitleFormatting.song(entry.track.title))
                            .font(.subheadline.weight(.semibold))
                            // The row's height is worked out ahead for these lines (`QueueListHeights`).
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        SongTitleExplicitMark(itemId: entry.track.id, isExplicit: song.isExplicit)
                    }
                    // In History, a song Autoplay chose says so with Autoplay's own sign.
                    let subtitle = Text(
                        SongRowFormatting.subtitle(
                            MediaTitleFormatting.artist(entry.track.artist), duration: entry.track.duration))
                    (chosenByAutoplay ? Text("\(Image(systemName: "infinity")) \(subtitle)") : subtitle)
                        .font(.footnote)
                        .foregroundStyle(color.dimmed(0.65))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                SongRowAccessories(itemId: entry.track.id, song: song, marksOwnSongs: true)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .accessibilityLabel(
            "Play \(MediaTitleFormatting.song(entry.track.title)), \(SongRowFormatting.subtitle(MediaTitleFormatting.artist(entry.track.artist), duration: entry.track.duration))"
        )
        .accessibilityHint(chosenByAutoplay ? Text("Chosen by Autoplay") : Text(""))
    }

    /// A played song (History has no section) that Autoplay added.
    private var chosenByAutoplay: Bool { section == nil && entry.origin == .autoplay }
}

struct QueueRowMoveActions: ViewModifier {
    var up: (@MainActor () -> Void)? = nil
    var down: (@MainActor () -> Void)? = nil
    var playingNext: (@MainActor () -> Void)? = nil
    var continuePlaying: (@MainActor () -> Void)? = nil
    /// The Add to Queue swipe: the end of the listener's own queue. It does nothing for a row already there.
    var addToQueue: (@MainActor () -> Void)? = nil
    var remove: (@MainActor () -> Void)? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        if let up, let down, let playingNext, let continuePlaying, let addToQueue, let remove {
            content
                .accessibilityAction(named: "Move Up") { up() }
                .accessibilityAction(named: "Move Down") { down() }
                .accessibilityAction(named: "Move to Playing Next") { playingNext() }
                .accessibilityAction(named: "Move to Continue Playing") { continuePlaying() }
                .accessibilityAction(named: "Play Last") { addToQueue() }
                .accessibilityAction(named: "Remove") { remove() }
        } else {
            content
        }
    }
}

/// Hands queue changes, the queue page appearing and Reduce Motion to the shared presentation. Kept out of Now
/// Playing's long modifier chain, which the compiler can't type-check in reasonable time with these added.
struct QueuePresentationSync: ViewModifier {
    let presentation: QueuePresentation
    let queue: PlayQueue
    var isLoadingAutoplay = false
    let isPresented: Bool
    let reduceMotion: Bool
    @Environment(\.displayScale) private var displayScale

    private struct ArtworkRequest: Hashable {
        let urls: [URL]
        let pixelSize: Int
    }

    private var artworkRequest: ArtworkRequest {
        var urls: [URL] = []
        if isPresented {
            let upcoming = [queue.playingNext, queue.continuePlaying, queue.autoplay].lazy.joined().prefix(3)
            let entries = [queue.current, queue.previousEntry].compactMap { $0 } + Array(upcoming)
            for entry in entries {
                if let url = entry.track.artworkURL, !urls.contains(url) { urls.append(url) }
            }
        }
        return ArtworkRequest(urls: urls, pixelSize: max(1, Int(NowPlayingHeaderCover.side * displayScale)))
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: queue, initial: true) { update() }
            .onChange(of: isLoadingAutoplay) { update() }
            .onChange(of: isPresented) { update() }
            .onChange(of: reduceMotion) { update() }
            .task(id: artworkRequest) {
                let request = artworkRequest
                // A 42-point row can occupy a smaller image-cache bucket than the 56-point header.
                for url in request.urls {
                    guard !Task.isCancelled else { return }
                    _ = try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: request.pixelSize)
                }
            }
    }

    private func update() {
        presentation.update(
            queue, isLoadingAutoplay: isLoadingAutoplay, isPresented: isPresented, reduceMotion: reduceMotion)
    }
}
