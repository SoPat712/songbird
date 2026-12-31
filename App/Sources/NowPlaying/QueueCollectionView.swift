import Ambience
import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// A single native reorder range with fixed-height hosted rows.
struct QueueCollectionView: UIViewRepresentable {
    let queue: PlayQueue
    let decision: QueueTransitionDecision
    let animatesList: Bool
    let autoplayRows: [QueueEntry]
    let showsAutoplay: Bool
    var isLoadingAutoplay = false
    let reducesMotion: Bool
    let isPresented: Bool
    let color: Color
    var background: Color = ArtworkPalette.nowPlayingFallback.background
    let onJump: @MainActor (UUID) -> Void
    let onRemove: @MainActor (UUID) -> Void
    let onMove: @MainActor ([QueueListOrder.Move]) -> Void
    let onClear: @MainActor (PlayQueue.Section) -> Void
    var showsNextCard = false
    let onShuffle: @MainActor (Bool) -> Void
    let onRepeat: @MainActor (RepeatMode) -> Void
    let onAutoplay: @MainActor (Bool) -> Void
    var onRenewAutoplay: @MainActor () -> Void = {}
    var earlierQueues: [EarlierQueue] = []
    var onBringBack: @MainActor (EarlierQueue.ID) -> Void = { _ in }
    @Environment(\.nowPlayingStillness) private var stillness
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.playerIsWide) private var playerIsWide
    // Hosted rows don't inherit the SwiftUI environment; the song menu and row marks need these.
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(BrowseRouter.self) private var router: BrowseRouter?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> QueueNativeCollectionView {
        context.coordinator.makeCollectionView()
    }

    func updateUIView(_ collectionView: QueueNativeCollectionView, context: Context) {
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UIGestureRecognizerDelegate {
        private typealias ID = QueueListOrder.ID
        private typealias DataSource = UICollectionViewDiffableDataSource<Int, ID>
        private typealias Snapshot = NSDiffableDataSourceSnapshot<Int, ID>

        /// Position is deliberately absent: a skip does not change the remaining songs' content.
        private struct Row: Equatable {
            struct Controls: Equatable {
                let isShuffled: Bool
                let repeatMode: RepeatMode
                let isAutoplayOn: Bool
                /// Songs for Autoplay are being looked for. Only the row with its button shows that.
                let isLoadingAutoplay: Bool
                /// The queues to bring back, in that row as well.
                let earlierQueues: [EarlierQueue]
            }

            let id: ID
            let entry: QueueEntry?
            let section: PlayQueue.Section?
            let contextTitle: String?
            let canClear: Bool
            let isEnabled: Bool
            let controls: Controls?

            init(
                _ item: QueueListOrder.Item, queue: PlayQueue, isLoadingAutoplay: Bool, earlierQueues: [EarlierQueue]
            ) {
                id = item.id
                entry = item.entry
                section = item.section
                contextTitle = item.id == .header(.continuePlaying) ? queue.context?.displayTitle : nil
                canClear =
                    switch item.id {
                    case .header(.playingNext): !queue.playingNext.isEmpty
                    case .header(.continuePlaying): !queue.continuePlaying.isEmpty
                    default: false
                    }
                isEnabled = item.entry == nil || item.section != .autoplay || queue.isAutoplayOn
                controls =
                    item.id == .afterThat || item.id == .nextCard
                    ? Controls(
                        isShuffled: queue.isShuffled, repeatMode: queue.repeatMode, isAutoplayOn: queue.isAutoplayOn,
                        isLoadingAutoplay: item.id == .afterThat && isLoadingAutoplay,
                        earlierQueues: item.id == .afterThat ? earlierQueues : []
                    ) : nil
            }

            var isEditable: Bool { entry != nil && section != nil && isEnabled }

            func height(
                _ heights: QueueListHeights, cardHeight: CGFloat, showsNextCard: Bool, buttonCount: Int
            ) -> CGFloat {
                if id == .nextCard { return cardHeight }
                // The worded buttons with a little air around them.
                if id == .afterThat { return CGFloat(heights.buttons(count: buttonCount)) }
                if id == .autoplayLoading { return CGFloat(heights.song) * 3 }
                if entry != nil { return CGFloat(heights.song) }
                if id == .header(.continuePlaying), !showsNextCard {
                    return CGFloat(heights.continuePlaying(hasContext: contextTitle != nil))
                }
                return CGFloat(heights.header)
            }
        }

        private struct Content: Equatable {
            let history: [QueueEntry]
            let playingNext: [QueueEntry]
            let continuePlaying: [QueueEntry]
            let autoplay: [QueueEntry]
            let context: QueueContext?
            let showsAutoplay: Bool
            let isLoadingAutoplay: Bool
            let isAutoplayOn: Bool
            let color: Color
            let background: Color
            let reducesMotion: Bool
            let dynamicTypeSize: DynamicTypeSize
            let usesTabletLayout: Bool
            let playerIsWide: Bool
            let showsNextCard: Bool
            let isShuffled: Bool
            let repeatMode: RepeatMode
            let earlierQueues: [EarlierQueue]

            @MainActor
            init(_ parent: QueueCollectionView, queue: PlayQueue? = nil, autoplayRows: [QueueEntry]? = nil) {
                let queue = queue ?? parent.queue
                history = queue.history
                playingNext = queue.playingNext
                continuePlaying = queue.continuePlaying
                autoplay = autoplayRows ?? parent.autoplayRows
                context = queue.context
                showsAutoplay = parent.showsAutoplay
                isLoadingAutoplay = parent.isLoadingAutoplay
                isAutoplayOn = queue.isAutoplayOn
                color = parent.color
                background = parent.background
                reducesMotion = parent.reducesMotion
                dynamicTypeSize = parent.dynamicTypeSize
                usesTabletLayout = parent.usesTabletLayout
                playerIsWide = parent.playerIsWide
                showsNextCard = parent.showsNextCard
                isShuffled = queue.isShuffled
                repeatMode = queue.repeatMode
                earlierQueues = parent.earlierQueues
            }
        }

        private var parent: QueueCollectionView
        /// The newest state not yet shown, while the list is out of sight (`update`).
        private var held: QueueCollectionView?
        private var heldTask: Task<Void, Never>?
        private var content: Content?
        private var rows: [Row] = [] {
            didSet { labelIDs = rows.filter { $0.entry == nil && $0.id != .autoplayLoading }.map(\.id) }
        }
        /// The section labels among `rows`. Every frame of a scroll asks where they are, and walking a queue of
        /// thousands for a handful of them would cost each of those frames.
        private var labelIDs: [ID] = []
        /// The tops of the section labels, read when a drag begins, and how many of them are above the top edge.
        private var sectionStops: [CGFloat] = []
        private var topStop: Int?
        private let detentFeedback = UISelectionFeedbackGenerator()
        private weak var reorderHold: UILongPressGestureRecognizer?
        private var isReordering = false
        private weak var heldCell: UICollectionViewCell?
        private var reorderEndedAt = Date.distantPast
        private var rowsByID: [ID: Row] = [:]
        private var order: QueueListOrder?
        private var heights: QueueListHeights
        private var cardHeight: CGFloat
        private static var heightCache: [UIContentSizeCategory: QueueListHeights] = [:]
        private weak var collectionView: QueueNativeCollectionView?
        private var dataSource: DataSource?
        private var layout: QueueCollectionLayout?
        private var needsAnchor = true
        /// The list has been put at its start once.
        private var hasAnchored = false
        private var isApplying = false
        /// Until the list is first shown its rows are made one at a time, out of sight. All at once they held the
        /// player still for a tenth of a second, just after it had opened.
        private var buildsAhead = false
        private var filling: Task<Void, Never>?
        /// When the listener last picked a song here: the change that follows shows what comes after it.
        private var pickedAt: Date?
        /// Every row the queue shows once History has caught up.
        private var targetRows: [Row] = []
        private var pendingHistory: Task<Void, Never>?

        init(_ parent: QueueCollectionView) {
            self.parent = parent
            heights = Self.heights(for: parent.dynamicTypeSize)
            cardHeight = Self.cardHeight(for: parent.dynamicTypeSize)
        }

        func makeCollectionView() -> QueueNativeCollectionView {
            var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
            configuration.showsSeparators = false
            configuration.backgroundColor = .clear
            configuration.leadingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.swipeActions(at: indexPath, edge: .leading)
            }
            configuration.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.swipeActions(at: indexPath, edge: .trailing)
            }
            let layout = QueueCollectionLayout(configuration: configuration)
            let collectionView = QueueNativeCollectionView(frame: .zero, collectionViewLayout: layout)
            collectionView.backgroundColor = .clear
            collectionView.contentInsetAdjustmentBehavior = .never
            collectionView.showsVerticalScrollIndicator = false
            collectionView.showsHorizontalScrollIndicator = false
            collectionView.isPrefetchingEnabled = true
            collectionView.selfSizingInvalidation = .disabled
            // Not editing: a list refuses swipes while editing. The reorder handles show and work regardless.
            collectionView.allowsSelectionDuringEditing = true
            collectionView.delegate = self
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(reorderHoldChanged(_:)))
            hold.minimumPressDuration = 0.18
            hold.delegate = self
            collectionView.addGestureRecognizer(hold)
            reorderHold = hold
            // The list has no name of its own: with one, VoiceOver found a single group here and none of its rows.
            collectionView.register(QueueFixedHeightCell.self, forCellWithReuseIdentifier: QueueFixedHeightCell.reuseID)
            collectionView.isAtStart = { [weak self] in self?.hasAnchored == true && self?.isAtAnchor == true }
            collectionView.onViewportChange = { [weak self] in self?.viewportChanged(wasAtStart: $0) }
            collectionView.takesDrag = { [weak self] in self?.takesDrag(at: $0, toTheRight: $1) ?? false }
            collectionView.onAppear = { [weak self] in self?.pageAppeared() }
            collectionView.restingOffsets = { [weak self] in self?.currentSectionStops() ?? [] }
            self.collectionView = collectionView
            self.layout = layout
            // The field behind the page grows the coming song's colors out of its card, wherever the list has
            // scrolled it to.
            AmbientPlace.shared.followCard(on: .upNext) { [weak self] in self?.nextCardFrameOnScreen() }
            let dataSource = DataSource(collectionView: collectionView) { [weak self] collectionView, indexPath, id in
                guard let self,
                    let row = self.rowsByID[id],
                    let cell = collectionView.dequeueReusableCell(
                        withReuseIdentifier: QueueFixedHeightCell.reuseID, for: indexPath
                    ) as? QueueFixedHeightCell
                else { return nil }
                if self.buildsAhead { self.leaveEmpty(cell, row: row) } else { self.configure(cell, row: row) }
                return cell
            }
            dataSource.reorderingHandlers.canReorderItem = { [weak self] id in
                id != .nextCard && self?.rowsByID[id]?.isEditable == true
            }
            dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
                // UIKit calls this while it is still applying the drop's own snapshot, and a snapshot applied from
                // in here is an exception: the app closed on a drop that moved a song to another group (seen in
                // the simulator). The drop is taken up on the main queue's next turn.
                let ids = transaction.finalSnapshot.itemIdentifiers
                Task { @MainActor [weak self] in self?.didReorder(ids) }
            }
            self.dataSource = dataSource
            buildsAhead = !parent.isPresented
            return collectionView
        }

        private func leaveEmpty(_ cell: QueueFixedHeightCell, row: Row) {
            cell.awaitedRow = row.id
            cell.fixedHeight = height(of: row)
            cell.backgroundConfiguration = .clear()
            cell.accessories = []
            cell.contentConfiguration = nil
            guard filling == nil else { return }
            filling = Task { @MainActor [weak self] in
                while (try? await Task.sleep(for: .milliseconds(24))) != nil, let self, self.fillNextRow() {}
            }
        }

        /// Makes one of the rows left empty, unless the page is being used. Returns whether there may be more.
        private func fillNextRow() -> Bool {
            if parent.stillness?.isStill() == false { return true }
            for case let cell as QueueFixedHeightCell in collectionView?.visibleCells ?? [] where fill(cell) {
                return true
            }
            filling = nil
            return false
        }

        @discardableResult
        private func fill(_ cell: QueueFixedHeightCell) -> Bool {
            guard let id = cell.awaitedRow, let row = rowsByID[id] else { return false }
            configure(cell, row: row)
            return true
        }

        private func finishBuilding() {
            guard buildsAhead else { return }
            buildsAhead = false
            filling?.cancel()
            filling = nil
            for case let cell as QueueFixedHeightCell in collectionView?.visibleCells ?? [] { fill(cell) }
        }

        func collectionView(
            _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath
        ) {
            // One made ahead, below the edge, and never filled.
            if !buildsAhead, let cell = cell as? QueueFixedHeightCell { fill(cell) }
        }

        /// A list nobody can see (its pane isn't the one showing; the cover's page and the lyrics show none of it)
        /// follows a change once Now Playing has been left alone for a moment, not in the change's own frame. On
        /// a test phone (`StallStacks`) every song change rebuilt this list twice, once for the queue
        /// and once more when the new song's colors arrived, 17 ms of a 165 ms freeze with the lyrics showing.
        /// Shown sooner, it catches up at once, in the switch that shows it.
        func update(_ next: QueueCollectionView) {
            // Rows changed under a row being dragged would end the drag, or drop it elsewhere: they wait for it.
            guard !isReordering else {
                held = next
                heldTask?.cancel()
                heldTask = nil
                return
            }
            let hides =
                !QueueListHold.isOff
                && QueueListHold.holds(isPresented: next.isPresented, hasContent: content != nil)
            guard hides, Content(next) != content else {
                held = nil
                heldTask?.cancel()
                heldTask = nil
                take(next)
                return
            }
            held = next
            heldTask?.cancel()
            heldTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: NowPlayingStillness.rest)
                while !Task.isCancelled, let self, self.held?.stillness?.isStill() == false {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled, let self, let held = self.held else { return }
                self.held = nil
                self.heldTask = nil
                self.take(held)
            }
        }

        private func take(_ next: QueueCollectionView) {
            let previous = parent
            parent = next
            if next.isPresented { finishBuilding() }
            let nextContent = Content(next)
            let contentChanged = content != nextContent
            let appeared = !previous.isPresented && next.isPresented
            // Portrait is already anchored while hidden; showing it must not trigger another list layout, unless the
            // listener had scrolled away before leaving.
            let returns = appeared && (!next.showsNextCard || !isAtAnchor)
            guard contentChanged || returns else { return }
            let animate = next.isPresented && next.animatesList && content != nil && !appeared
            if returns { needsAnchor = true }

            if contentChanged {
                let previousContent = content
                content = nextContent
                let sizeChanged = previousContent?.dynamicTypeSize != next.dynamicTypeSize
                let reconfigureAll =
                    sizeChanged || previousContent?.color != next.color
                    || previousContent?.background != next.background
                    || previousContent?.reducesMotion != next.reducesMotion
                    || previousContent?.usesTabletLayout != next.usesTabletLayout
                    || previousContent?.playerIsWide != next.playerIsWide
                    || previousContent?.showsNextCard != next.showsNextCard
                if sizeChanged {
                    heights = Self.heights(for: next.dynamicTypeSize)
                    cardHeight = Self.cardHeight(for: next.dynamicTypeSize)
                }
                let nextOrder = QueueListOrder(
                    queue: next.queue, autoplayRows: next.autoplayRows, showsAutoplay: next.showsAutoplay,
                    isLoadingAutoplay: next.isLoadingAutoplay
                )
                let nextRows = (next.showsNextCard ? nextOrder.nextCardItems : nextOrder.items).map {
                    Row(
                        $0, queue: next.queue, isLoadingAutoplay: next.isLoadingAutoplay,
                        earlierQueues: next.earlierQueues)
                }
                let crossfade =
                    next.reducesMotion
                    || (previous.queue.current?.id != next.queue.current?.id && next.decision.direction == .crossfade)
                    || previous.queue.isShuffled != next.queue.isShuffled
                targetRows = nextRows
                let shownHistory = rows.prefix { $0.section == nil }
                if animate, !crossfade, shownHistory != nextRows.prefix(while: { $0.section == nil }), !isShowingHistory
                {
                    // The skip's frame changes only the upcoming rows. History, out of view above, follows once
                    // the slide has settled, so its update and offset correction never share a frame with it.
                    apply(
                        Array(shownHistory) + nextRows.filter { $0.section != nil },
                        reconfigureAll: reconfigureAll, animate: true, crossfade: false
                    )
                    scheduleHistory()
                } else {
                    cancelHistory()
                    apply(nextRows, reconfigureAll: reconfigureAll, animate: animate, crossfade: crossfade)
                }
                order = nextOrder
                if sizeChanged { layout?.invalidateLayout() }
            }
            anchorIfNeeded()
        }

        private func configure(_ cell: QueueFixedHeightCell, row: Row) {
            cell.awaitedRow = nil
            cell.fixedHeight = height(of: row)
            cell.backgroundConfiguration = .clear()
            cell.backgroundColor = .clear
            cell.accessories = row.isEditable && row.id != .nextCard ? [reorderHandle()] : []
            cell.isUserInteractionEnabled = row.isEnabled
            cell.accessibilityElementsHidden = !row.isEnabled
            cell.contentConfiguration = UIHostingConfiguration {
                hostedContent(row)
                    .foregroundStyle(parent.color)
                    .dynamicTypeSize(parent.dynamicTypeSize)
                    .environment(\.usesTabletLayout, parent.usesTabletLayout)
                    .environment(\.heldMenusAreDark, true)
                    .environment(parent.accounts)
                    .environment(parent.factsStore)
                    .environment(parent.player)
                    .environment(parent.router)
            }
            .margins(.horizontal, 20)
            .margins(.vertical, 0)
            .minSize(width: 0, height: 0)
        }

        /// The first song under the next-song card that can play: the one the card will stand for next.
        private var songAfterTheCard: PlayableTrack? {
            guard let card = rows.firstIndex(where: { $0.id == .nextCard }) else { return nil }
            return rows[(card + 1)...].first { $0.entry != nil && $0.isEnabled }?.entry?.track
        }

        @ViewBuilder
        private func hostedContent(_ row: Row) -> some View {
            if row.id == .nextCard, let entry = row.entry {
                QueueNextCard(
                    entry: entry, following: songAfterTheCard, color: parent.color,
                    waitsForSkip: row.controls?.repeatMode == .one,
                    onJump: { [weak self] in self?.jump(.nextCard) },
                    moveActions: moveActions(for: entry.id),
                    showsSongMenu: parent.accounts != nil && parent.player != nil && parent.router != nil
                )
                .modifier(AutoplaySongFade(isPicked: entry.origin == .autoplay))
            } else if row.id == .autoplayLoading {
                ShimmerSkeleton(
                    count: 3, showsTitle: false, rowVerticalPadding: max(0, (CGFloat(heights.song) - 44) / 2),
                    tint: .white,
                    fillOpacity: ArtworkPalette.nowPlayingPlaceholderOpacity(on: parent.background)
                )
                .environment(\.colorScheme, .dark)
                .accessibilityLabel("Loading Autoplay")
            } else if row.id == .afterThat {
                // Shuffle, Repeat and Autoplay written out, where an "Up next" line with three round buttons stood:
                // the words say what each does and the list starts as high as before.
                QueueButtons(
                    queue: parent.queue, color: parent.color,
                    onShuffle: { [weak self] in self?.parent.onShuffle($0) },
                    onRepeat: { [weak self] in self?.parent.onRepeat($0) },
                    onAutoplay: { [weak self] in self?.parent.onAutoplay($0) },
                    onRenewAutoplay: { [weak self] in self?.parent.onRenewAutoplay() },
                    earlierQueues: row.controls?.earlierQueues ?? [],
                    onBringBack: { [weak self] in self?.parent.onBringBack($0) },
                    isLoadingAutoplay: row.controls?.isLoadingAutoplay == true,
                    hugsWords: parent.playerIsWide
                )
                .padding(.vertical, 4)
            } else if let entry = row.entry {
                QueueSongRow(
                    entry: entry, color: parent.color,
                    onJump: { [weak self] in self?.jump(row.id) },
                    section: row.section,
                    moveActions: row.isEditable ? moveActions(for: entry.id) : QueueRowMoveActions(),
                    showsSongMenu: parent.accounts != nil && parent.player != nil && parent.router != nil
                )
                .equatable()
                .modifier(AutoplaySongFade(isPicked: entry.origin == .autoplay && row.section == .autoplay))
                // The cell itself is hidden from VoiceOver while the row is off: saying it here as well, also when it's
                // on, brought the row's own hidden parts back, and every song was read as a favorite.
                .allowsHitTesting(row.isEnabled)
            } else {
                QueueCollectionHeader(
                    id: row.id, contextTitle: row.contextTitle, canClear: row.canClear,
                    color: parent.color,
                    onClear: { [weak self] in
                        if let section = row.section { self?.parent.onClear(section) }
                    },
                    showsNextCard: parent.showsNextCard
                )
            }
        }

        private func moveActions(for entryID: UUID) -> QueueRowMoveActions {
            QueueRowMoveActions(
                up: { [weak self] in self?.move(entryID, by: -1) },
                down: { [weak self] in self?.move(entryID, by: 1) },
                playingNext: { [weak self] in self?.move(entryID, to: .playingNext) },
                continuePlaying: { [weak self] in self?.move(entryID, to: .continuePlaying) },
                addToQueue: { [weak self] in self?.perform(.addToQueue, for: entryID) },
                remove: { [weak self] in self?.remove(entryID) }
            )
        }

        private func jump(_ id: ID) {
            // The dragged row travels under the finger, so letting go of it reads as a tap on its button.
            guard !isReordering, Date().timeIntervalSince(reorderEndedAt) > 0.5 else { return }
            guard let row = rowsByID[id], row.isEnabled, let entry = row.entry else { return }
            pickedAt = Date()
            parent.onJump(entry.id)
        }

        private func row(for entryID: UUID) -> Row? {
            if let row = rowsByID[.entry(entryID)] { return row }
            let card = rowsByID[.nextCard]
            return card?.entry?.id == entryID ? card : nil
        }

        private func height(of row: Row) -> CGFloat {
            row.height(
                heights, cardHeight: cardHeight, showsNextCard: parent.showsNextCard,
                buttonCount: parent.accounts?.musicFeatures.showsRadio != false ? 3 : 2)
        }

        private func upcomingAnchor(in rows: [Row]) -> ID {
            guard parent.showsNextCard else { return .header(.playingNext) }
            return .afterThat
        }

        private func remove(_ entryID: UUID) {
            guard row(for: entryID)?.isEditable == true else { return }
            parent.onRemove(entryID)
        }

        private func move(_ entryID: UUID, to section: PlayQueue.Section) {
            guard row(for: entryID)?.isEditable == true else { return }
            parent.onMove([.init(entryID: entryID, section: section, index: 0)])
        }

        private func move(_ entryID: UUID, by offset: Int) {
            guard let row = row(for: entryID), row.isEditable, let section = row.section else { return }
            let entries = order?.items.filter { $0.section == section && $0.entry != nil } ?? []
            guard let index = entries.firstIndex(where: { $0.entry?.id == entryID }),
                entries.indices.contains(index + offset)
            else { return }
            parent.onMove([.init(entryID: entryID, section: section, index: index + offset)])
        }

        /// Resolved against the queue when asked, so a row already first or last isn't offered a move that does nothing.
        private func rowActions(for row: Row) -> QueueRowActions {
            guard let entry = row.entry else { return .empty }
            return QueueRowActions(
                entryID: entry.id, isEditable: row.isEditable,
                playingNext: parent.queue.playingNext.map(\.id),
                continuePlaying: parent.queue.continuePlaying.map(\.id)
            )
        }

        private func perform(_ swipe: QueueRowActions.Swipe, for entryID: UUID) {
            guard let row = row(for: entryID) else { return }
            let actions = rowActions(for: row)
            switch swipe {
            case .remove:
                if actions.canRemove { remove(entryID) }
            case .addToQueue:
                if let move = actions.addToQueue { parent.onMove([move]) }
            }
        }

        private enum SwipeEdge { case leading, trailing }

        private func swipeActions(at indexPath: IndexPath, edge: SwipeEdge) -> UISwipeActionsConfiguration? {
            guard let id = dataSource?.itemIdentifier(for: indexPath),
                let row = rowsByID[id], let entry = row.entry
            else { return nil }
            let actions = rowActions(for: row)
            let swipes = edge == .leading ? actions.leadingSwipes : actions.trailingSwipes
            guard !swipes.isEmpty else { return nil }
            return UISwipeActionsConfiguration(actions: swipes.map { contextualAction($0, for: entry.id) })
        }

        /// Whether a sideways drag from here is the list's own: a swipe the row has that way, or closing an open one.
        private func takesDrag(at point: CGPoint, toTheRight: Bool) -> Bool {
            guard let collectionView else { return false }
            if collectionView.visibleCells.contains(where: { $0.configurationState.isSwiped }) { return true }
            guard let path = collectionView.indexPathForItem(at: point),
                let row = dataSource?.itemIdentifier(for: path).flatMap({ rowsByID[$0] })
            else { return false }
            let actions = rowActions(for: row)
            let isLeading = toTheRight == (collectionView.effectiveUserInterfaceLayoutDirection == .leftToRight)
            return !(isLeading ? actions.leadingSwipes : actions.trailingSwipes).isEmpty
        }

        private func contextualAction(_ swipe: QueueRowActions.Swipe, for entryID: UUID) -> UIContextualAction {
            let title: String
            let symbol: String
            switch swipe {
            case .addToQueue:
                title = String(localized: "Play Last")
                symbol = "text.line.last.and.arrowtriangle.forward"
            case .remove:
                title = String(localized: "Remove")
                symbol = "trash"
            }
            let action = UIContextualAction(
                style: swipe == .remove ? .destructive : .normal, title: swipe == .remove ? title : nil
            ) { [weak self] _, _, completion in
                self?.perform(swipe, for: entryID)
                completion(true)
            }
            action.image = UIImage(systemName: symbol)
            action.image?.accessibilityLabel = title
            switch swipe {
            // Play Last's orange, as on every song row's swipe (`SongRowSwipe.fill`).
            case .addToQueue: action.backgroundColor = .systemOrange
            case .remove: break
            }
            return action
        }

        private func didReorder(_ finalIDs: [ID]) {
            guard let order else { return }
            // Only Playing Next and below can move; a History that hasn't caught up yet doesn't change the moves.
            let moves: [QueueListOrder.Move]
            if parent.showsNextCard {
                let targetHistory = order.items.prefix { $0.section == nil }.map(\.id)
                let upcoming = finalIDs.drop {
                    switch $0 {
                    case .historyHeader, .historyEntry: true
                    default: false
                    }
                }
                moves = order.moves(fromNextCardOrder: targetHistory + upcoming)
            } else {
                let targetHistory = order.items.map(\.id).prefix { $0 != .header(.playingNext) }
                moves = order.moves(to: Array(targetHistory) + finalIDs.drop { $0 != .header(.playingNext) })
            }
            guard !moves.isEmpty else { return }
            var queue = parent.queue
            // The queue can have moved on while the finger held the row; the list catches up after the drop.
            var live = held?.queue
            var liveMoves: [QueueListOrder.Move] = []
            for move in moves {
                queue.move(move.entryID, to: move.section, at: move.index)
                guard let now = live else {
                    liveMoves.append(move)
                    continue
                }
                let index = QueueListOrder.index(
                    of: move.entryID, droppedAt: move.index, in: queue.entries(in: move.section).map(\.id),
                    now: now.entries(in: move.section).map(\.id))
                live?.move(move.entryID, to: move.section, at: index)
                liveMoves.append(.init(entryID: move.entryID, section: move.section, index: index))
            }
            var visibleAutoplayIDs = Set(parent.autoplayRows.map(\.id))
            for move in moves where move.section == .autoplay { visibleAutoplayIDs.insert(move.entryID) }
            let autoplayRows = queue.autoplay.filter { visibleAutoplayIDs.contains($0.id) }
            // Adopt UIKit's committed order now; the presentation's immediate update then has an empty diff.
            let nextOrder = QueueListOrder(
                queue: queue, autoplayRows: autoplayRows, showsAutoplay: parent.showsAutoplay,
                isLoadingAutoplay: parent.isLoadingAutoplay
            )
            let fullRows = (parent.showsNextCard ? nextOrder.nextCardItems : nextOrder.items).map {
                Row(
                    $0, queue: queue, isLoadingAutoplay: parent.isLoadingAutoplay, earlierQueues: parent.earlierQueues)
            }
            targetRows = fullRows
            let nextRows =
                pendingHistory == nil
                ? fullRows : Array(rows.prefix { $0.section == nil }) + fullRows.filter { $0.section != nil }
            if parent.showsNextCard {
                // A drop can empty a group; remove its header from UIKit's committed order immediately.
                apply(nextRows, reconfigureAll: false, animate: parent.isPresented, crossfade: parent.reducesMotion)
            } else {
                let oldRowsByID = rowsByID
                rows = nextRows
                rowsByID = Dictionary(uniqueKeysWithValues: nextRows.map { ($0.id, $0) })
                if let dataSource {
                    var snapshot = dataSource.snapshot()
                    let shownIDs = Set(snapshot.itemIdentifiers)
                    let changed = nextRows.filter { shownIDs.contains($0.id) && oldRowsByID[$0.id] != $0 }.map(\.id)
                    if !changed.isEmpty {
                        snapshot.reconfigureItems(changed)
                        dataSource.apply(snapshot, animatingDifferences: false)
                    }
                }
            }
            self.order = nextOrder
            content = Content(parent, queue: queue, autoplayRows: autoplayRows)
            parent.onMove(liveMoves)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            targetIndexPathForMoveOfItemFromOriginalIndexPath originalIndexPath: IndexPath,
            atCurrentIndexPath currentIndexPath: IndexPath,
            toProposedIndexPath proposedIndexPath: IndexPath
        ) -> IndexPath {
            guard let dataSource else { return currentIndexPath }
            var ids = dataSource.snapshot().itemIdentifiers
            guard ids.indices.contains(originalIndexPath.item) else { return currentIndexPath }
            ids.remove(at: originalIndexPath.item)
            let header: Int?
            if parent.showsNextCard {
                header = ids.firstIndex {
                    if case .header = $0 { return true }
                    return false
                }
            } else {
                header = ids.firstIndex(of: .header(.playingNext))
            }
            guard let header else { return currentIndexPath }
            // Just above the next-song card is a place too: the song then plays next.
            if parent.showsNextCard, let card = ids.firstIndex(of: .nextCard), proposedIndexPath.item <= card {
                return IndexPath(item: card, section: 0)
            }
            let maximum: Int
            if !parent.queue.isAutoplayOn, let autoplay = ids.firstIndex(of: .header(.autoplay)) {
                maximum = autoplay
            } else if let loading = ids.firstIndex(of: .autoplayLoading) {
                maximum = loading
            } else {
                maximum = ids.count
            }
            return IndexPath(item: min(max(proposedIndexPath.item, header + 1), maximum), section: 0)
        }

        private func apply(_ nextRows: [Row], reconfigureAll: Bool, animate: Bool, crossfade: Bool) {
            guard let collectionView, let dataSource, let layout else { return }
            isApplying = true
            defer { isApplying = false }
            let oldRows = rows
            let nextHistory = nextRows.prefix { $0.section == nil }
            let historyIDs = Set(nextHistory.map(\.id))
            let intermediate = Array(nextHistory) + oldRows.filter { $0.section != nil && !historyIDs.contains($0.id) }
            let oldHistory = oldRows.prefix { $0.section == nil }

            if oldHistory != nextHistory {
                let anchor = visibleAnchor(from: oldRows, to: intermediate, in: collectionView)
                let existingIDs = Set(dataSource.snapshot().itemIdentifiers)
                var historySnapshot = snapshot(for: intermediate)
                let changedHistory = nextHistory.filter {
                    existingIDs.contains($0.id) && (reconfigureAll || rowsByID[$0.id] != $0)
                }.map(\.id)
                historySnapshot.reconfigureItems(changedHistory)
                rows = intermediate
                rowsByID = Dictionary(uniqueKeysWithValues: intermediate.map { ($0.id, $0) })
                layout.animatesTransition = false
                UIView.performWithoutAnimation {
                    // Estimated offset first, so the History change lands outside the visible rows and makes no
                    // cells; then the anchor's real frame sets it exactly (rows never shown keep estimated heights).
                    updateBottomInset(estimatedFor: intermediate)
                    collectionView.setContentOffset(CGPoint(x: 0, y: anchor.estimatedOffset), animated: false)
                    dataSource.apply(historySnapshot, animatingDifferences: false)
                    updateBottomInset()
                    if let top = frameMinY(of: anchor.id) {
                        collectionView.setContentOffset(CGPoint(x: 0, y: top - anchor.screenY), animated: false)
                    }
                }
            }

            let previousIDs = dataSource.snapshot().itemIdentifiers
            let previousRowsByID = rowsByID
            rows = nextRows
            rowsByID = Dictionary(uniqueKeysWithValues: nextRows.map { ($0.id, $0) })
            var snapshot = snapshot(for: nextRows)
            let survivingIDs = Set(previousIDs)
            let changed = nextRows.filter {
                survivingIDs.contains($0.id) && (reconfigureAll || previousRowsByID[$0.id] != $0)
            }.map(\.id)
            snapshot.reconfigureItems(changed)
            let structuralChange = previousIDs != snapshot.itemIdentifiers
            guard structuralChange || !changed.isEmpty else { return }
            // Room never shrinks before the update, so removing a row can't clamp the offset mid-animation.
            updateBottomInset(estimatedFor: nextRows, growOnly: true)
            defer { updateBottomInset() }
            let resting = structuralChange ? offset(keeping: intermediate, in: nextRows) : nil
            layout.restingOffset = resting
            defer { layout.restingOffset = nil }
            func settle() {
                guard let resting, abs(collectionView.contentOffset.y - resting) > 0.5 else { return }
                collectionView.contentOffset.y = resting
            }
            layout.setTransition(
                parent.decision, oldIDs: previousIDs, newIDs: snapshot.itemIdentifiers,
                animated: animate && !crossfade, reducesMotion: parent.reducesMotion
            )
            if animate && crossfade {
                UIView.transition(
                    with: collectionView, duration: 0.2,
                    options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction]
                ) {
                    dataSource.apply(snapshot, animatingDifferences: false)
                    settle()
                    collectionView.layoutIfNeeded()
                }
            } else if animate {
                UIView.animate(
                    springDuration: 0.35, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction]
                ) {
                    dataSource.apply(snapshot, animatingDifferences: true)
                    settle()
                }
            } else {
                UIView.performWithoutAnimation {
                    dataSource.apply(snapshot, animatingDifferences: false)
                    settle()
                }
            }
        }

        private var isShowingHistory: Bool {
            guard let collectionView, let top = frameMinY(of: upcomingAnchor(in: rows)) else { return false }
            return top > collectionView.contentOffset.y + 1
        }

        private func scheduleHistory() {
            pendingHistory?.cancel()
            pendingHistory = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                while !Task.isCancelled, self?.parent.stillness?.isMoving == true {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled else { return }
                self?.flushHistory()
            }
        }

        private func cancelHistory() {
            pendingHistory?.cancel()
            pendingHistory = nil
        }

        private func flushHistory() {
            cancelHistory()
            guard rows.prefix(while: { $0.section == nil }) != targetRows.prefix(while: { $0.section == nil }) else {
                return
            }
            apply(targetRows, reconfigureAll: false, animate: false, crossfade: false)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            if pendingHistory != nil { flushHistory() }
            sectionStops = currentSectionStops()
            topStop = nil
        }

        /// Section labels are detents: a scroll that would stop near one comes to rest with the
        /// label at the top. A hard flick travels freely, and nothing changes how far the list can scroll. How near
        /// is `QueueSnap`'s: about one song (it should pull towards them, yet not from so far that
        /// the rows by a label can't be scrolled precisely).
        func scrollViewWillEndDragging(
            _ scrollView: UIScrollView, withVelocity velocity: CGPoint,
            targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            let limit = max(
                0, scrollView.contentSize.height + scrollView.contentInset.bottom - scrollView.bounds.height)
            sectionStops = currentSectionStops()
            guard
                let rest = QueueSnap.rest(
                    target: targetContentOffset.pointee.y, speed: velocity.y, stops: sectionStops, limit: limit,
                    reach: CGFloat(QueueSnap.reachInRows * heights.song)
                )
            else { return }
            guard QueueSnap.springs(speed: velocity.y) else {
                targetContentOffset.pointee.y = rest
                return
            }
            // Let go slowly near a label: UIKit has no momentum to bend towards it and moved the list there in a
            // jump or a crawl. The list stops under the finger instead and springs the label into place, with the
            // same tick a label gives passing the top.
            let here = scrollView.contentOffset
            targetContentOffset.pointee = here
            guard abs(rest - here.y) > 0.5 else { return }
            DispatchQueue.main.async { [weak self] in
                guard !scrollView.isTracking else { return }
                self?.detentFeedback.selectionChanged()
                UIView.animate(
                    withDuration: QueueSnap.springDuration, delay: 0, usingSpringWithDamping: QueueSnap.springDamping,
                    initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    scrollView.contentOffset = CGPoint(x: here.x, y: rest)
                }
            }
        }

        /// One light tick each time a section's label passes the top under the finger or while coasting.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard scrollView.isTracking || scrollView.isDecelerating, !sectionStops.isEmpty else { return }
            let offset = scrollView.contentOffset.y
            let passed = sectionStops.filter { $0 <= offset + 1 }.count
            if let topStop, topStop != passed { detentFeedback.selectionChanged() }
            topStop = passed
        }

        /// The three bars at a row's trailing edge. The system's own handle takes the row the instant it is touched,
        /// so a scroll that began on it moved a song; this one is only a picture, and a short hold on it lifts the
        /// row. VoiceOver moves rows through their own actions.
        private func reorderHandle() -> UICellAccessory {
            let handle = UIImageView(image: UIImage(systemName: "line.3.horizontal"))
            let needsContrast = collectionView?.traitCollection.accessibilityContrast == .high
            handle.tintColor = UIColor(parent.color).withAlphaComponent(needsContrast ? 0.8 : 0.45)
            handle.isAccessibilityElement = false
            return .customView(
                configuration: .init(
                    customView: handle, placement: .trailing(displayed: .always), reservedLayoutWidth: .standard,
                    maintainsFixedSize: true
                ))
        }

        /// Where a hold may lift a row: the handle's end of an editable row.
        private func reorderPath(at point: CGPoint) -> IndexPath? {
            guard let collectionView, let path = collectionView.indexPathForItem(at: point),
                let id = dataSource?.itemIdentifier(for: path), id != .nextCard, rowsByID[id]?.isEditable == true,
                let cell = collectionView.cellForItem(at: path)
            else { return nil }
            let x = collectionView.convert(point, to: cell).x
            let onHandle =
                collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
                ? x < 60 : x > cell.bounds.width - 60
            return onHandle ? path : nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === reorderHold, let collectionView else { return true }
            return reorderPath(at: gestureRecognizer.location(in: collectionView)) != nil
        }

        /// The hosted row's own SwiftUI recognizer is active from the first touch and otherwise keeps the hold from
        /// ever beginning; scrolling stays exclusive, so a lifted row never scrolls the list under it.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            gestureRecognizer === reorderHold && !(otherGestureRecognizer is UIPanGestureRecognizer)
        }

        @objc private func reorderHoldChanged(_ hold: UILongPressGestureRecognizer) {
            guard let collectionView else { return }
            let point = hold.location(in: collectionView)
            switch hold.state {
            case .began:
                guard let path = reorderPath(at: point), collectionView.beginInteractiveMovementForItem(at: path) else {
                    return
                }
                isReordering = true
                lift(collectionView.cellForItem(at: path))
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            case .changed:
                if isReordering { collectionView.updateInteractiveMovementTargetPosition(point) }
            case .ended:
                if isReordering { collectionView.endInteractiveMovement() }
                reorderEnded()
            default:
                if isReordering { collectionView.cancelInteractiveMovement() }
                reorderEnded()
            }
        }

        /// A held song lies on dark glass: without it, its name and the names it passes over could not be told apart.
        /// It takes its color from what is behind it, since the page's colors move and a plate in one of them stood
        /// out where another one lay.
        private func lift(_ cell: UICollectionViewCell?) {
            var plate = UIBackgroundConfiguration.clear()
            plate.visualEffect = UIBlurEffect(style: .systemThinMaterialDark)
            plate.cornerRadius = SongbirdRadius.coverRow + 6
            plate.backgroundInsets = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4)
            heldCell = cell
            UIView.animate(withDuration: 0.18) { cell?.backgroundConfiguration = plate }
        }

        private func setDown() {
            let cell = heldCell
            heldCell = nil
            UIView.animate(withDuration: 0.25, delay: 0.12) { cell?.backgroundConfiguration = .clear() }
        }

        private func reorderEnded() {
            isReordering = false
            setDown()
            reorderEndedAt = Date()
            guard held != nil else { return }
            // A song that ended meanwhile shows once the drop itself has been taken up (`didReorder`).
            heldTask?.cancel()
            heldTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, !self.isReordering, let held = self.held else { return }
                self.held = nil
                self.heldTask = nil
                self.update(held)
            }
        }

        private func currentSectionStops() -> [CGFloat] {
            var stops: [CGFloat] = []
            for id in labelIDs {
                guard let top = frameMinY(of: id), stops.last.map({ top - $0 > 1 }) ?? true else { continue }
                stops.append(top)
            }
            return stops
        }

        private func snapshot(for rows: [Row]) -> Snapshot {
            var snapshot = Snapshot()
            snapshot.appendSections([0])
            snapshot.appendItems(rows.map(\.id))
            return snapshot
        }

        private struct Anchor {
            let id: ID
            /// Where the anchor sits in the viewport, kept across the History change.
            let screenY: CGFloat
            /// The offset from computed heights, close enough to keep new History rows out of view.
            let estimatedOffset: CGFloat
        }

        private func visibleAnchor(
            from oldRows: [Row], to nextRows: [Row], in collectionView: UICollectionView
        ) -> Anchor {
            let nextIDs = Set(nextRows.map(\.id))
            let offset = collectionView.contentOffset.y
            // A surviving visible History row anchors itself; appending below it must not move it.
            let id =
                collectionView.indexPathsForVisibleItems.sorted().compactMap { path -> ID? in
                    guard oldRows.indices.contains(path.item) else { return nil }
                    if let attributes = collectionView.layoutAttributesForItem(at: path),
                        attributes.frame.maxY <= offset
                    {
                        return nil
                    }
                    let id = oldRows[path.item].id
                    return nextIDs.contains(id) ? id : nil
                }.first ?? upcomingAnchor(in: nextRows)
            func top(of id: ID, in rows: [Row]) -> CGFloat {
                rows.prefix { $0.id != id }.reduce(0) { $0 + height(of: $1) }
            }
            return Anchor(
                id: id, screenY: (frameMinY(of: id) ?? offset) - offset,
                estimatedOffset: offset + top(of: id, in: nextRows) - top(of: id, in: oldRows)
            )
        }

        /// Where the list is to stand once its upcoming rows have changed: at its start after the listener picked a
        /// song here, else with the row at its top where it was. Rows that go above the ones on screen moved
        /// everything up under the finger, and a jump deep into a long queue landed far past it. Nil leaves it.
        private func offset(keeping oldRows: [Row], in nextRows: [Row]) -> CGFloat? {
            guard let collectionView, let start = frameMinY(of: upcomingAnchor(in: rows)) else { return nil }
            if let picked = pickedAt {
                pickedAt = nil
                if Date().timeIntervalSince(picked) < 1 { return start }
            }
            guard collectionView.contentOffset.y > start + 1 else { return nil }
            let anchor = visibleAnchor(from: oldRows, to: nextRows, in: collectionView)
            let end = nextRows.reduce(collectionView.contentInset.bottom) { $0 + height(of: $1) }
            return min(max(start, anchor.estimatedOffset), max(start, end - collectionView.bounds.height))
        }

        /// The next-song card on screen this instant: its cell, less the room around the card inside it.
        private func nextCardFrameOnScreen() -> CGRect? {
            guard let collectionView, collectionView.window != nil, let path = dataSource?.indexPath(for: .nextCard),
                let cell = collectionView.layoutAttributesForItem(at: path)?.frame
            else { return nil }
            let card = CGRect(x: cell.minX + 14, y: cell.minY + 6, width: cell.width - 28, height: cell.height - 14)
            return collectionView.convert(card, to: nil)
        }

        private func frameMinY(of id: ID) -> CGFloat? {
            guard let collectionView, let path = dataSource?.indexPath(for: id) else { return nil }
            return collectionView.layoutAttributesForItem(at: path)?.frame.minY
        }

        /// Room below the last row so Playing Next can reach the top, from the layout's real frames.
        private func updateBottomInset() {
            guard let collectionView, let top = frameMinY(of: upcomingAnchor(in: rows)) else { return }
            let below = collectionView.collectionViewLayout.collectionViewContentSize.height - top
            setBottomInset(max(0, collectionView.bounds.height - below))
        }

        private func updateBottomInset(estimatedFor rows: [Row], growOnly: Bool = false) {
            guard let collectionView else { return }
            let upcomingHeight = rows.filter { $0.section != nil }.reduce(0) { $0 + height(of: $1) }
            let bottom = max(0, collectionView.bounds.height - upcomingHeight)
            setBottomInset(growOnly ? max(bottom, collectionView.contentInset.bottom) : bottom)
        }

        private func setBottomInset(_ bottom: CGFloat) {
            guard let collectionView, collectionView.contentInset.bottom != bottom else { return }
            collectionView.contentInset.bottom = bottom
        }

        private func viewportChanged(wasAtStart: Bool) {
            // The player's pull resizes the list many times over: one resting at its start stays there, and one the
            // listener scrolled keeps the row at its top. Every resize threw it back to the start.
            if !hasAnchored || wasAtStart || isAtAnchor { needsAnchor = true }
            guard !isApplying else { return }
            updateBottomInset()
            anchorIfNeeded()
            guard !needsAnchor, let collectionView, !collectionView.isTracking else { return }
            let end = collectionView.contentSize.height + collectionView.contentInset.bottom
            let limit = max(0, end - collectionView.bounds.height)
            if collectionView.contentOffset.y > limit {
                collectionView.setContentOffset(CGPoint(x: 0, y: limit), animated: false)
            }
        }

        /// Whether the list rests where it opens: at the first song that is coming, below History.
        private var isAtAnchor: Bool {
            guard let collectionView, let top = frameMinY(of: upcomingAnchor(in: rows)) else { return true }
            return abs(top - collectionView.contentOffset.y) <= 1
        }

        private func pageAppeared() {
            needsAnchor = true
            anchorIfNeeded()
        }

        private func anchorIfNeeded() {
            guard needsAnchor, !isApplying, parent.isPresented || parent.showsNextCard,
                let collectionView, collectionView.window != nil, collectionView.bounds.height > 0,
                !rows.isEmpty
            else { return }
            needsAnchor = false
            hasAnchored = true
            UIView.performWithoutAnimation {
                collectionView.layoutIfNeeded()
                updateBottomInset()
                collectionView.setContentOffset(
                    CGPoint(x: 0, y: frameMinY(of: upcomingAnchor(in: rows)) ?? 0), animated: false)
            }
        }

        private static func cardHeight(for size: DynamicTypeSize) -> CGFloat {
            QueueNextCard.height(
                compatibleWith: UITraitCollection(preferredContentSizeCategory: size.queueContentSizeCategory))
        }

        private static func heights(for size: DynamicTypeSize) -> QueueListHeights {
            let category = size.queueContentSizeCategory
            if let cached = heightCache[category] { return cached }
            let traits = UITraitCollection(preferredContentSizeCategory: category)
            let heights = QueueListHeights(
                subheadline: Double(
                    UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).lineHeight),
                footnote: Double(UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits).lineHeight),
                headline: Double(UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits).lineHeight),
                isAccessibilitySize: size.isAccessibilitySize
            )
            heightCache[category] = heights
            return heights
        }
    }
}

/// Viewport changes anchor once; scrolling has no measurement callback.
final class QueueNativeCollectionView: UICollectionView {
    /// Called with whether the list stood at its start before it changed height.
    var onViewportChange: ((_ wasAtStart: Bool) -> Void)?
    var isAtStart: (() -> Bool)?
    var takesDrag: ((_ point: CGPoint, _ toTheRight: Bool) -> Bool)?
    var onAppear: (() -> Void)?
    /// The offsets at which a section label sits exactly at the top edge (the list's detents).
    var restingOffsets: (() -> [CGFloat])?
    private var viewportHeight: CGFloat = 0
    private var stoodAtStart = false
    /// The moving row's center when its reorder handle was grabbed.
    private var reorderStart: CGPoint?
    /// How far the grab sat from the handle's center.
    private var grabOffset: CGPoint?

    /// How tall the soft edge at the top grows once rows have scrolled under it.
    private static let topFade: CGFloat = 22
    private var fade: CAGradientLayer?

    /// The rows reach under the Home indicator. A hosted row of a fixed height that did moved its cover and name up
    /// out of the indicator's area, over the row above, whatever safe area the row itself ignored.
    override var safeAreaInsets: UIEdgeInsets { .zero }

    // A list that grows past its last row is scrolled back by UIKit at once, before it can be asked where it stood.
    override var frame: CGRect {
        willSet { viewportWillChange(to: newValue.height) }
    }

    override var bounds: CGRect {
        willSet { viewportWillChange(to: newValue.height) }
    }

    private func viewportWillChange(to height: CGFloat) {
        guard height != bounds.height, !stoodAtStart else { return }
        stoodAtStart = isAtStart?() ?? false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        softenTopEdge()
        let stoodAtStart = stoodAtStart
        self.stoodAtStart = false
        guard bounds.height != viewportHeight else { return }
        viewportHeight = bounds.height
        onViewportChange?(stoodAtStart)
    }

    /// Rows scrolled up under the header fade out over the last few points instead of being cut along a line
    /// (a row was sliced in half under the header). Where the list rests
    /// with a row's own top at the edge there is nothing to soften and no mask at all, so its glass buttons are
    /// drawn as they always were: at its start, and with a section label at the top, which is where the list
    /// opens once there is History above it (the top edge of Shuffle, Repeat and Autoplay was
    /// softened there). The soft edge grows in with the first points of scrolling away from such a place.
    private func softenTopEdge() {
        let offset = contentOffset.y
        let away = (restingOffsets?() ?? []).reduce(offset + adjustedContentInset.top) { min($0, abs($1 - offset)) }
        guard away > 0.5, bounds.height > 0 else {
            if fade != nil {
                layer.mask = nil
                fade = nil
            }
            return
        }
        let mask =
            fade
            ?? {
                let layer = CAGradientLayer()
                layer.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
                layer.startPoint = CGPoint(x: 0.5, y: 0)
                layer.endPoint = CGPoint(x: 0.5, y: 1)
                return layer
            }()
        // The mask moves with the list's bounds as it scrolls, and grows in with the first points of scrolling.
        let height = min(Self.topFade, away)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = bounds
        mask.locations = [0, NSNumber(value: Double(height / bounds.height)), 1]
        CATransaction.commit()
        if fade == nil {
            fade = mask
            layer.mask = mask
        }
    }

    #if DEBUG
    /// `-SongbirdDebugHoldSong` (test builds): opens a song's menu as touch and hold does, for a picture of it.
    private func debugHoldSong() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, let cell = visibleCells.sorted(by: { $0.frame.minY < $1.frame.minY }).dropFirst(3).first
            else { return }
            var views: [UIView] = [cell.contentView]
            while let view = views.popLast() {
                if let menu = view.interactions.lazy.compactMap({ $0 as? UIContextMenuInteraction }).first {
                    let open = NSSelectorFromString("_presentMenuAtLocation:")
                    guard let method = class_getInstanceMethod(type(of: menu), open) else { return }
                    typealias Open = @convention(c) (NSObject, Selector, CGPoint) -> Void
                    unsafeBitCast(method_getImplementation(method), to: Open.self)(
                        menu, open, CGPoint(x: view.bounds.width / 3, y: view.bounds.midY))
                    return
                }
                views += view.subviews
            }
        }
    }
    #endif

    override func didMoveToWindow() {
        super.didMoveToWindow()
        #if DEBUG
        if window != nil, ProcessInfo.processInfo.arguments.contains("-SongbirdDebugHoldSong") { debugHoldSong() }
        #endif
        if window != nil { onAppear?() }
    }

    override func beginInteractiveMovementForItem(at indexPath: IndexPath) -> Bool {
        let center =
            cellForItem(at: indexPath)?.center ?? collectionViewLayout.layoutAttributesForItem(at: indexPath)?.center
        grabOffset = nil
        guard super.beginInteractiveMovementForItem(at: indexPath) else {
            reorderStart = nil
            return false
        }
        reorderStart = center
        return true
    }

    /// A list cell's reorder handle aims every target at its own center under the finger, so a row grabbed anywhere
    /// but the handle's exact center jumped by that distance the moment the hold began. The first target's distance
    /// from the resting row is that grab offset; taking it off every target keeps the row where the finger took it.
    override func updateInteractiveMovementTargetPosition(_ targetPosition: CGPoint) {
        guard let reorderStart else { return super.updateInteractiveMovementTargetPosition(targetPosition) }
        let offset = grabOffset ?? CGPoint(x: targetPosition.x - reorderStart.x, y: targetPosition.y - reorderStart.y)
        grabOffset = offset
        super.updateInteractiveMovementTargetPosition(
            CGPoint(x: targetPosition.x - offset.x, y: targetPosition.y - offset.y))
    }

    override func endInteractiveMovement() {
        reorderStart = nil
        grabOffset = nil
        super.endInteractiveMovement()
    }

    override func cancelInteractiveMovement() {
        reorderStart = nil
        grabOffset = nil
        super.cancelInteractiveMovement()
    }
}

/// UIKit can request fitting attributes, but it never measures the hosted SwiftUI hierarchy.
private final class QueueFixedHeightCell: UICollectionViewListCell {
    static let reuseID = "QueueSong"
    var fixedHeight: CGFloat = 54
    /// The row this cell stands for while it is still empty.
    var awaitedRow: QueueListOrder.ID?

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        let attributes = layoutAttributes.copy() as! UICollectionViewLayoutAttributes
        attributes.size.height = fixedHeight
        return attributes
    }
}

private final class QueueCollectionLayout: UICollectionViewCompositionalLayout {
    var animatesTransition = false
    /// Where the list is to stand after the update being applied, moving with its rows; nil leaves it where it is.
    var restingOffset: CGFloat?
    private var decision = QueueTransitionDecision.crossfade
    private var appearingPath: IndexPath?
    private var disappearingPath: IndexPath?
    private var reducesMotion = false

    init(configuration: UICollectionLayoutListConfiguration) {
        let layoutConfiguration = UICollectionViewCompositionalLayoutConfiguration()
        layoutConfiguration.contentInsetsReference = .none
        super.init(
            sectionProvider: { _, environment in
                let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
                section.contentInsets = .zero
                return section
            }, configuration: layoutConfiguration)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func targetIndexPath(
        forInteractivelyMovingItem previousIndexPath: IndexPath, withPosition position: CGPoint
    ) -> IndexPath {
        let proposed = super.targetIndexPath(forInteractivelyMovingItem: previousIndexPath, withPosition: position)
        guard proposed != previousIndexPath, let other = layoutAttributesForItem(at: proposed),
            let held = layoutAttributesForItem(at: previousIndexPath)
        else { return proposed }
        let item = QueueReorderPlace.target(
            proposed: proposed.item, current: previousIndexPath.item, y: position.y, over: other.frame,
            height: held.size.height)
        return IndexPath(item: item, section: proposed.section)
    }

    func setTransition(
        _ decision: QueueTransitionDecision, oldIDs: [QueueListOrder.ID], newIDs: [QueueListOrder.ID], animated: Bool,
        reducesMotion: Bool
    ) {
        self.decision = decision
        self.reducesMotion = reducesMotion
        animatesTransition = animated
        appearingPath = decision.rowID.flatMap { newIDs.firstIndex(of: .entry($0)) }.map {
            IndexPath(item: $0, section: 0)
        }
        disappearingPath = decision.rowID.flatMap { oldIDs.firstIndex(of: .entry($0)) }.map {
            IndexPath(item: $0, section: 0)
        }
    }

    override func targetContentOffset(forProposedContentOffset proposed: CGPoint) -> CGPoint {
        restingOffset.map { CGPoint(x: proposed.x, y: $0) }
            ?? super.targetContentOffset(forProposedContentOffset: proposed)
    }

    override func initialLayoutAttributesForAppearingItem(
        at itemIndexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard
            let attributes = super.initialLayoutAttributesForAppearingItem(at: itemIndexPath)?.copy()
                as? UICollectionViewLayoutAttributes
        else { return nil }
        if animatesTransition, itemIndexPath == appearingPath, decision.direction == .backward {
            attributes.alpha = 0
            if !reducesMotion { attributes.transform = CGAffineTransform(translationX: 0, y: -24) }
        }
        return attributes
    }

    override func finalLayoutAttributesForDisappearingItem(
        at itemIndexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard
            let attributes = super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath)?.copy()
                as? UICollectionViewLayoutAttributes
        else { return nil }
        if animatesTransition, itemIndexPath == disappearingPath, decision.direction == .forward {
            attributes.alpha = 0
            if !reducesMotion { attributes.transform = CGAffineTransform(translationX: 0, y: -24) }
        }
        return attributes
    }
}

private struct QueueCollectionHeader: View {
    let id: QueueListOrder.ID
    let contextTitle: String?
    let canClear: Bool
    let color: Color
    let onClear: @MainActor () -> Void
    var showsNextCard = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var clearSize: CGFloat = 14

    var body: some View {
        switch id {
        case .historyHeader: sectionTitle(String(localized: "History"))
        case .header(.autoplay): sectionTitle(String(localized: "Autoplay"))
        case .header(.playingNext): playingNextHeader
        case .header(.continuePlaying): continuePlayingHeader
        case .entry, .historyEntry, .nextCard, .afterThat, .autoplayLoading: EmptyView()
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline.bold())
            .modifier(QueueHeaderFit())
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private var playingNextHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Playing Next")
                .font(.headline.bold())
                .modifier(QueueHeaderFit())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            clearButton(spoken: "Clear Playing Next")
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
    }

    private func clearButton(spoken: LocalizedStringKey) -> some View {
        Button(action: onClear) {
            Text("Clear")
                .font(.system(size: clearSize, weight: .semibold))
                .foregroundStyle(color.dimmed(0.75))
                // Its text ends where the handles below it do.
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken)
        .disabled(!canClear)
    }

    private var continuePlayingHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            continuePlayingTitle
            clearButton(spoken: "Clear Continue Playing")
        }
        .contentShape(.rect)
    }

    private var continuePlayingTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsNextCard {
                Text(contextTitle.map { String(localized: "From \($0)") } ?? String(localized: "Continue Playing"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color.dimmed(0.6))
                    .lineLimit(1)
            } else {
                Text("Continue Playing")
                    .font(.headline.bold())
                    .modifier(QueueHeaderFit())
                if let contextTitle {
                    Text("from \(contextTitle)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(color.dimmed(0.6))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .contentShape(.rect)
    }
}

/// A section label keeps to its one line: its row's height is worked out ahead for one line of headline text, so at
/// the largest sizes "Playing Next" was cut to "Playing…". It shrinks a little instead.
private struct QueueHeaderFit: ViewModifier {
    func body(content: Content) -> some View {
        content.lineLimit(1).minimumScaleFactor(0.6)
    }
}

extension DynamicTypeSize {
    fileprivate var queueContentSizeCategory: UIContentSizeCategory {
        switch self {
        case .xSmall: .extraSmall
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .xLarge: .extraLarge
        case .xxLarge: .extraExtraLarge
        case .xxxLarge: .extraExtraExtraLarge
        case .accessibility1: .accessibilityMedium
        case .accessibility2: .accessibilityLarge
        case .accessibility3: .accessibilityExtraLarge
        case .accessibility4: .accessibilityExtraExtraLarge
        case .accessibility5: .accessibilityExtraExtraExtraLarge
        @unknown default: .large
        }
    }
}
