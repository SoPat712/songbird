import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// One menu row for an item's library state: Add to Library or Request for Library, or, once one was
/// sent, how far allstarr has got, as a row that can't be tapped.
struct LibraryAdditionMenuButton: View {
    let item: LibraryAdditionPresentation.MenuItem
    /// Whether an add that takes in the whole album says so, as it does from a song's menu.
    var namesAlbum = false
    /// One of three buttons side by side at the top of a song's menu: there a second line is cut off after a few
    /// words, so the title stands alone and VoiceOver still reads the rest.
    var isCompact = false
    let send: @MainActor (AllstarrLibraryAction, AllstarrLibraryUnit) -> Void

    var body: some View {
        switch item {
        case .action(let action, let unit, let retry):
            actionButton(action, unit: unit, retry: retry)
        case .status(let status):
            statusButton(status)
        }
    }

    private func actionButton(_ action: AllstarrLibraryAction, unit: AllstarrLibraryUnit, retry: Bool) -> some View {
        let title = LibraryAdditionPresentation.actionTitle(action, namesAlbum: namesAlbum && unit == .album)
        // A second text is the menu row's subtitle.
        return Button {
            send(action, unit)
        } label: {
            Text(title)
            if retry { Text(LibraryAdditionPresentation.retryDetail) }
            Image(systemName: LibraryAdditionPresentation.actionSymbol(action))
                .accessibilityHidden(true)
        }
        .accessibilityLabel(title)
        .accessibilityValue(retry ? LibraryAdditionPresentation.retryDetail : "")
        .accessibilityHint(LibraryAdditionPresentation.actionHint(action))
    }

    private func statusButton(_ status: LibraryAdditionPresentation.Status) -> some View {
        Button {
        } label: {
            Text(status.title)
            if !isCompact, let detail = status.detail { Text(detail) }
            Image(systemName: status.systemImage)
                .accessibilityHidden(true)
        }
        .disabled(true)
        .accessibilityLabel(status.title)
        .accessibilityValue(status.detail ?? "")
    }
}

/// The album menu's Add to Library or Request for Library, for an album that streams through allstarr.
/// Nothing shows for a library album, or on a server without the feature.
struct AlbumLibraryMenuItems: View {
    /// Where in the menu this stands. The menu asks at both of its places, and the item shows at the one that fits it.
    enum Place {
        /// Among the icons at the top, as in a song's menu: an add or request not tried yet.
        case icons
        /// A row of its own: how far one has got, or that the last try failed. Why is on a second line, which is cut
        /// off among the icons.
        case row
        /// VoiceOver's actions, which list only what can be done; the state is in the menu.
        case actions

        func holds(_ item: LibraryAdditionPresentation.MenuItem) -> Bool {
            switch (self, item) {
            case (.icons, .action(_, _, let retry)): !retry
            case (.row, .action(_, _, let retry)): retry
            case (.actions, .action), (.row, .status): true
            case (.actions, .status), (.icons, .status): false
            }
        }
    }

    let album: AlbumSummary
    let place: Place
    /// Shows a failure on the album page; false when it couldn't, so it's a notice instead.
    var report: @MainActor (LibraryAdditionFailure) -> Bool = { _ in false }
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?

    var body: some View {
        if let factsStore, let item = menuItem(factsStore), place.holds(item) {
            LibraryAdditionMenuButton(item: item) { action, unit in
                LibraryAdditionSender.send(
                    itemId: album.id, title: MediaTitleFormatting.album(album.title), unit: unit, action: action,
                    store: factsStore, report: report
                )
            }
        }
    }

    private func menuItem(_ store: ItemFactsStore) -> LibraryAdditionPresentation.MenuItem? {
        let capabilities = accounts.currentCapabilities
        guard
            LibraryAdditionPresentation.isAvailable(
                isAllstarr: accounts.currentConnection?.isAllstarr == true, capabilities: capabilities
            ), LibraryAdditionPresentation.isStreaming(album.id)
        else { return nil }
        return LibraryAdditionPresentation.menuItem(
            itemId: album.id, isExternal: nil, state: store.libraryState(for: album.id),
            capabilities: capabilities, unit: .album
        )
    }
}

/// Sends an add or request from a menu. The menu has closed by the time allstarr answers: success starts the
/// add's notice at the top of the screen (from the store's receipt, named by `title`) and is announced to
/// VoiceOver, and a failure goes to `report`, or is a notice when the screen that sent it can't show it.
@MainActor
enum LibraryAdditionSender {
    static func send(
        itemId: String, title: String, unit: AllstarrLibraryUnit, action: AllstarrLibraryAction,
        store: ItemFactsStore, report: @escaping @MainActor (LibraryAdditionFailure) -> Bool
    ) {
        let generation = store.generation
        let account = store.libraryAccountGeneration
        Task { @MainActor in
            do {
                guard let receipt = try await store.addToLibrary(itemId, unit: unit, title: title),
                    store.generation == generation
                else { return }
                if receipt.id == nil, let state = receipt.resultingState, state != .adding {
                    // The store follows an add by its id. One that ended at once, such as a song already in the
                    // library, has none, and a tap that showed nothing looked like a tap that did nothing.
                    AdditionNoticeCenter.shared.show(
                        AllstarrAdditionUpdate(
                            id: UUID().uuidString, itemId: receipt.itemId ?? itemId, state: state,
                            libraryItemId: receipt.libraryItemId, reason: receipt.reason,
                            steps: AllstarrAdditionSteps(title: title, unit: receipt.unit ?? unit)
                        ))
                }
                if let words = LibraryAdditionPresentation.sentAnnouncement(receipt, title: title) {
                    UIAccessibility.post(notification: .announcement, argument: words)
                }
            } catch {
                guard store.libraryAccountGeneration == account, !(error is CancellationError) else { return }
                let failure = LibraryAdditionPresentation.failure(error, action: action)
                if !report(failure) {
                    AdditionNoticeCenter.shared.showFailure(
                        itemId: itemId, title: title, unit: unit, message: failure.message)
                }
            }
        }
    }
}
