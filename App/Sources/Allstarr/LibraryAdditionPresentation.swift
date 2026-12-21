import Foundation
import ServerKit
import SongbirdModels
import SwiftUI

/// An add or request that didn't go through, for the screen that offered it to show.
struct LibraryAdditionFailure: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

extension View {
    /// The alert for an add or request that didn't go through; dismissing it clears the failure.
    func libraryFailureAlert(_ failure: Binding<LibraryAdditionFailure?>) -> some View {
        alert(
            failure.wrappedValue?.title ?? "",
            isPresented: Binding(
                get: { failure.wrappedValue != nil },
                set: { if !$0 { failure.wrappedValue = nil } }
            )
        ) {
            Button("OK", role: .cancel) { failure.wrappedValue = nil }
        } message: {
            Text(failure.wrappedValue?.message ?? "")
        }
    }
}

/// Words and symbols for Add to Library and Request for Library, shared by the song menu, the album
/// menu and Settings › Library requests. Callers check `isAvailable` first, so a plain Jellyfin server, or an
/// allstarr without the feature, never shows any of it.
enum LibraryAdditionPresentation {
    /// One menu row for an item: what to do about it, or how far allstarr has got.
    enum MenuItem: Equatable {
        /// `retry` when allstarr couldn't add it last time.
        case action(AllstarrLibraryAction, AllstarrLibraryUnit, retry: Bool)
        case status(Status)

        var isStatus: Bool {
            if case .status = self { return true }
            return false
        }
    }

    /// A state shown as a disabled menu row.
    struct Status: Equatable {
        let title: String
        var detail: String? = nil
        let systemImage: String
    }

    static func isAvailable(isAllstarr: Bool, capabilities: AllstarrCapabilities?) -> Bool {
        AllstarrPresentation.supports(.libraryAdditions, isAllstarr: isAllstarr, capabilities: capabilities)
    }

    /// allstarr's streaming songs and albums have `ext-` ids; anything else is already in the library.
    static func isStreaming(_ itemId: String) -> Bool {
        itemId.hasPrefix("ext-")
    }

    /// What one add from a song's menu takes in: the server's default, which can be the song's whole album.
    static func songUnit(_ capabilities: AllstarrCapabilities?) -> AllstarrLibraryUnit {
        capabilities?.libraryAdditions?.defaultUnit == AllstarrLibraryUnit.album.rawValue ? .album : .song
    }

    /// The row for a streaming item, or nil when there's nothing to show: it's already in the library, or this
    /// listener can't add it or ask for it. An item with no state of its own shows its album's (`albumState`),
    /// so a song of an album being added says so.
    static func menuItem(
        itemId: String, isExternal: Bool?, state: AllstarrLibraryState?, albumState: AllstarrLibraryState? = nil,
        capabilities: AllstarrCapabilities?, unit: AllstarrLibraryUnit
    ) -> MenuItem? {
        guard isStreaming(itemId) else { return nil }
        if let shown = state.flatMap(libraryStatus) ?? (state == nil ? albumState.flatMap(libraryStatus) : nil) {
            return .status(shown)
        }
        // Details saying it's the library's own song outrank its id.
        guard isExternal != false,
            let action = AllstarrLibraryState.action(for: state, rules: capabilities?.libraryAdditions)
        else { return nil }
        return .action(action, unit, retry: state?.state == .failed)
    }

    /// `namesAlbum` for an add from a song's menu that takes in the song's whole album.
    static func actionTitle(_ action: AllstarrLibraryAction, namesAlbum: Bool = false) -> String {
        switch (action, namesAlbum) {
        case (.add, false):
            String(localized: "Add to Library", comment: "Adds a streaming song or album to the listener's library.")
        case (.request, false):
            String(
                localized: "Request for Library",
                comment: "Asks the server's admin to add a streaming song or album to the library.")
        case (.add, true):
            String(
                localized: "Add Album to Library",
                comment: "Adds the album a streaming song is on to the listener's library.")
        case (.request, true):
            String(
                localized: "Request Album for Library",
                comment: "Asks the server's admin to add the album a streaming song is on.")
        }
    }

    static func actionSymbol(_ action: AllstarrLibraryAction) -> String {
        switch action {
        case .add: "book"
        case .request: "paperplane"
        }
    }

    static func actionHint(_ action: AllstarrLibraryAction) -> String {
        switch action {
        case .add: String(localized: "Adds it to your server's library.")
        case .request: String(localized: "Asks your server's admin to add it to the library.")
        }
    }

    /// The subtitle under an action whose last add failed.
    static var retryDetail: String {
        String(
            localized: "The last try didn't work", comment: "Under Add to Library after allstarr couldn't add the item."
        )
    }

    /// How far allstarr has got, as a disabled menu row; nil when the row should offer the action instead.
    static func libraryStatus(_ state: AllstarrLibraryState) -> Status? {
        switch state.state {
        case .notAdded, .inLibrary, .failed:
            return nil
        case .requested:
            return Status(
                title: String(
                    localized: "Requested",
                    comment: "A song or album waiting for the server's admin to approve adding it."),
                detail: String(localized: "Waiting for your server's admin"), systemImage: "clock"
            )
        case .waitingForAllowance:
            return Status(
                title: String(
                    localized: "Waiting to Add",
                    comment: "A library add past the listener's allowance, which starts by itself later."),
                detail: String(localized: "Starts when your add allowance frees up"), systemImage: "clock"
            )
        case .adding:
            return Status(title: addingTitle(state.progress), systemImage: "hourglass")
        case .added:
            return Status(title: String(localized: "Added to Library"), systemImage: "checkmark.circle")
        case .needsLook:
            // Held before anything went in (a check the server couldn't settle by itself): nothing was added, so
            // the row doesn't say it was.
            guard state.libraryItemId != nil else {
                return Status(
                    title: String(
                        localized: "Not Added Yet",
                        comment: "A library add the server is holding for a person to approve."),
                    detail: String(localized: "Needs an OK in the dashboard"), systemImage: "exclamationmark.circle"
                )
            }
            return Status(
                title: String(localized: "Added to Library"),
                detail: String(localized: "Part of it needs a look"), systemImage: "exclamationmark.circle"
            )
        case .declined:
            return Status(
                title: String(
                    localized: "Declined", comment: "The server's admin turned down a request to add a song or album."),
                detail: String(localized: "Your server's admin said no"), systemImage: "xmark.circle"
            )
        }
    }

    static func addingTitle(_ progress: Double?) -> String {
        guard let progress, progress.isFinite else { return String(localized: "Adding…") }
        let percentage = min(1, max(0, progress)).formatted(.percent.precision(.fractionLength(0)))
        return String(localized: "Adding… \(percentage)", comment: "A library add on its way, with how far it's got.")
    }

    // MARK: Settings › Library requests

    static func title(_ addition: AllstarrLibraryAddition) -> String {
        addition.unit == .album ? MediaTitleFormatting.album(addition.title) : MediaTitleFormatting.song(addition.title)
    }

    /// "Album · Artist", or just the kind when the server didn't send an artist.
    static func subtitle(_ addition: AllstarrLibraryAddition) -> String {
        let kind =
            addition.unit == .album
            ? String(localized: "Album", comment: "What a library request is for.")
            : String(localized: "Song", comment: "What a library request is for.")
        guard let artist = addition.artist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return kind
        }
        return "\(kind) · \(MediaTitleFormatting.artist(artist))"
    }

    /// The state line of a row in Settings › Library requests.
    static func rowStatus(_ addition: AllstarrLibraryAddition) -> String {
        switch addition.state {
        case .requested:
            return String(localized: "Waiting for approval")
        case .waitingForAllowance:
            return String(localized: "Waiting for your add allowance")
        case .adding:
            return addingTitle(addition.progress)
        case .added:
            return String(localized: "Added to your library")
        case .needsLook:
            switch addition.songsNeedingLook {
            case 0: return String(localized: "Added · needs a look")
            case 1: return String(localized: "Added · 1 song needs a look")
            case let count: return String(localized: "Added · \(count) songs need a look")
            }
        case .declined:
            return String(localized: "Declined")
        case .failed:
            guard let reason = reasonText(addition.reason) else { return String(localized: "Couldn't add it") }
            return String(localized: "Couldn't add it · \(reason)")
        case .notAdded:
            return String(localized: "Cancelled")
        case .inLibrary:
            return String(localized: "Already in your library")
        }
    }

    /// allstarr's reasons Songbird knows how to say; others are left unsaid rather than shown as codes.
    static func reasonText(_ reason: String?) -> String? {
        switch reason {
        case "noSource"?: return String(localized: "No source to add it from")
        case "notPermitted"?: return String(localized: "Not allowed on this server")
        default: return nil
        }
    }

    // MARK: Feedback

    static func failure(_ error: any Error, action: AllstarrLibraryAction) -> LibraryAdditionFailure {
        if case .server(_, ItemFactsStore.setupNeededCode?, let message?)? = error as? AllstarrServiceError {
            // The server's own sentence says what to do; where it is done goes with it.
            return LibraryAdditionFailure(
                title: String(localized: "Adding isn't set up yet"),
                message: String(localized: "\(message) Set it up in the dashboard under Settings › Library.")
            )
        }
        let title =
            action == .request
            ? String(localized: "Couldn't send request")
            : String(localized: "Couldn't add to library")
        return LibraryAdditionFailure(title: title, message: failureMessage(error))
    }

    /// Why an add failed, in the server's own words when it gave any. Every refusal used to read "Check your
    /// connection and try again", whatever the server had said, so neither the listener nor a bug report could tell
    /// a missing source from a full library folder from a dropped connection.
    static func failureMessage(_ error: any Error) -> String {
        switch error as? AllstarrServiceError {
        case .server(_, let code, let message)?:
            if let code, let refusal = refusalText(code) { return refusal }
            if let message = message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
                return String(localized: "Your server said: \(message)")
            }
            return String(localized: "Your server couldn't do that. Try again in a moment.")
        case .unavailable?:
            return String(localized: "Your server couldn't reach what it needed. Try again in a moment.")
        case .notFound?:
            return String(localized: "Your server can't find that any more.")
        case .conflict?:
            return String(localized: "Your server is already working on that.")
        case .invalidRequest?:
            return String(localized: "Your server couldn't do that. Try again in a moment.")
        case nil:
            // No answer at all: the request never reached the server, or its answer never came back.
            return String(localized: "Check your connection and try again.")
        }
    }

    private static func refusalText(_ code: String) -> String? {
        switch code {
        case "notPermitted": return String(localized: "Your server doesn't let this account add to the library.")
        case "noSource": return String(localized: "allstarr couldn't find this on any of your services.")
        default: return nil
        }
    }

    /// What VoiceOver hears once allstarr has taken an add, since the menu that sent it has closed; nil when the add
    /// has already ended, which its notice announces.
    static func sentAnnouncement(_ receipt: AllstarrLibraryAdditionReceipt, title: String) -> String? {
        if let state = receipt.resultingState, state != .adding { return nil }
        return switch receipt.kind {
        case .request?: String(localized: "Requested \(title) for your library.")
        case .addition?: String(localized: "Adding \(title) to your library.")
        case nil: String(localized: "Sent \(title) to your server.")
        }
    }
}
