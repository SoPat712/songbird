import Foundation

/// How much one add takes into the library: the song itself, or the whole album it's on.
public enum AllstarrLibraryUnit: String, Codable, Hashable, Sendable {
    case song, album
}

/// The listener's next step for a streaming song or album: put it in the library, or ask the server's admin to.
public enum AllstarrLibraryAction: Hashable, Sendable {
    case add, request
}

/// Where a streaming song or album stands with the listener's own library. allstarr sends it with an
/// item's details and in its library events; Songbird also sets it from an add's receipt so a menu shows the answer
/// at once.
public struct AllstarrLibraryState: Codable, Hashable, Sendable {
    /// How far an item has got. Raw values preserve the original names; Swift names avoid `none`, which
    /// reads as `Optional.none` wherever a state is optional.
    public enum State: String, Codable, Hashable, Sendable {
        /// Already in the library, so there's nothing to add.
        case inLibrary
        /// Streaming only, and nobody has asked for it yet.
        case notAdded = "none"
        /// Waiting for an admin to approve it in allstarr's dashboard.
        case requested
        /// Past the listener's add allowance: it starts by itself, oldest first, once the allowance frees up.
        case waitingForAllowance
        /// An admin turned the request down.
        case declined
        /// allstarr is bringing it into the library now.
        case adding
        /// Added, but something about it needs a person to check, such as a song allstarr couldn't match.
        case needsLook
        /// Placed in the library, with a backend scan queued; `libraryItemId` may arrive later.
        case added
        /// allstarr couldn't add it.
        case failed

        /// Reads allstarr's current and legacy state names, leaving unknown values unknown.
        public init?(serverValue: String) {
            switch serverValue {
            case "waitingForApproval": self = .requested
            case "done": self = .added
            case "cancelled": self = .notAdded
            default:
                guard let state = Self(rawValue: serverValue) else { return nil }
                self = state
            }
        }
    }

    /// What this listener may do about the item. Raw values are allstarr's.
    public enum Allowed: String, Codable, Hashable, Sendable {
        case add, request
        /// Neither; `reason` says why ("noSource", "notPermitted").
        case notAllowed = "none"
    }

    public var state: State
    /// Nil until allstarr has said for this item; the server's rule for everyone applies meanwhile.
    public var allowed: Allowed?
    /// allstarr's explanation for the current state, including a reviewer's decline note.
    public var reason: String?
    /// How far an add has got, from zero to one, while it's adding.
    public var progress: Double?
    public var additionId: String?
    public var requestId: String?
    /// The item's own Jellyfin id once it's in the library; the `ext-` id it streamed under stops being the
    /// right one to keep.
    public var libraryItemId: String?
    /// The listener's note to the admin, when they wrote one.
    public var note: String?

    /// Creates an item's library state, keeping unknown values unknown.
    public init(
        state: State, allowed: Allowed? = nil, reason: String? = nil, progress: Double? = nil,
        additionId: String? = nil, requestId: String? = nil, libraryItemId: String? = nil, note: String? = nil
    ) {
        self.state = state
        self.allowed = allowed
        self.reason = reason
        self.progress = progress
        self.additionId = additionId
        self.requestId = requestId
        self.libraryItemId = libraryItemId
        self.note = note
    }

    /// What a listener can do about a streaming item now: the item's own `allowed` once allstarr has said,
    /// otherwise the server's rule for everyone (adding directly wins over asking). Nil when there's nothing to
    /// do: it's in the library, on its way, waiting for approval, declined, or not allowed. An item whose add
    /// failed can be tried again. With the feature on but no rule sent, it's a request: the server decides
    /// either way, and an add that turns out to need approval would be the worse surprise.
    public static func action(
        for state: AllstarrLibraryState?, rules: AllstarrCapabilities.LibraryAdditions?
    ) -> AllstarrLibraryAction? {
        if let state {
            switch state.state {
            case .inLibrary, .requested, .waitingForAllowance, .declined, .adding, .needsLook, .added:
                return nil
            case .notAdded, .failed:
                break
            }
            switch state.allowed {
            case .add?: return .add
            case .request?: return .request
            case .notAllowed?: return nil
            case nil: break
            }
        }
        guard let rules else { return .request }
        if rules.canAddDirectly { return .add }
        return rules.requiresApproval ? .request : nil
    }
}

/// One of the listener's adds or requests, as allstarr lists them for Settings › Library requests.
public struct AllstarrLibraryAddition: Identifiable, Hashable, Sendable {
    /// Whether allstarr took the item in directly or sent it to an admin to approve.
    public enum Kind: String, Hashable, Sendable {
        case addition, request
    }

    public var id: String
    public var kind: Kind
    /// The streaming song or album that was added or asked for.
    public var itemId: String
    /// The original streaming item, when allstarr resolves the add to a different item.
    public var requestedItemId: String?
    public var unit: AllstarrLibraryUnit
    public var state: AllstarrLibraryState.State
    public var progress: Double?
    public var libraryItemId: String?
    public var reason: String?
    public var note: String?
    public var title: String?
    public var artist: String?
    public var createdAt: Date?
    /// Each song's own state for an album, so a song that needs a look can say so; empty for a single song.
    public var songs: [Song]
    /// allstarr spells `itemId` and `requestedItemId` its own way and lists the older ids of both here, which are the
    /// ids pages hold (`ext-…`). Empty when the two ids are those already.
    public var aliases: [String]

    /// Every id this add's item goes by: an item a page holds is this add's when its id is among them.
    public var itemIds: [String] { ([itemId, requestedItemId].compactMap { $0 } + aliases).filter { !$0.isEmpty } }

    /// Creates a listed add or request, keeping unknown values unknown.
    public init(
        id: String, kind: Kind, itemId: String, unit: AllstarrLibraryUnit, state: AllstarrLibraryState.State,
        requestedItemId: String? = nil, progress: Double? = nil, libraryItemId: String? = nil,
        reason: String? = nil, note: String? = nil,
        title: String? = nil, artist: String? = nil, createdAt: Date? = nil, songs: [Song] = [],
        aliases: [String] = []
    ) {
        self.id = id
        self.kind = kind
        self.itemId = itemId
        self.requestedItemId = requestedItemId
        self.unit = unit
        self.state = state
        self.progress = progress
        self.libraryItemId = libraryItemId
        self.reason = reason
        self.note = note
        self.title = title
        self.artist = artist
        self.createdAt = createdAt
        self.songs = songs
        self.aliases = aliases
    }

    /// One song of an album add.
    public struct Song: Hashable, Sendable {
        public var itemId: String
        public var state: AllstarrLibraryState.State
        public var libraryItemId: String?
        public var reason: String?

        /// Creates a song's state within an album add.
        public init(
            itemId: String, state: AllstarrLibraryState.State, libraryItemId: String? = nil, reason: String? = nil
        ) {
            self.itemId = itemId
            self.state = state
            self.libraryItemId = libraryItemId
            self.reason = reason
        }
    }

    /// Still on its way: a request waiting for approval, an add waiting for the allowance, or one allstarr is
    /// working on. Only these can be cancelled.
    public var isOpen: Bool { state == .requested || state == .waitingForAllowance || state == .adding }

    /// The songs of an album add that need a person to check them.
    public var songsNeedingLook: Int { songs.filter { $0.state == .needsLook }.count }
}

/// allstarr's answer to an add or cancellation, including where the item stands.
public struct AllstarrLibraryAdditionReceipt: Hashable, Sendable {
    /// The add's or request's id, for cancelling it; nil when the server didn't send one.
    public var id: String?
    /// Nil when allstarr accepted the add but its answer didn't say which it became.
    public var kind: AllstarrLibraryAddition.Kind?
    /// Nil when the server didn't send a recognized state.
    public var state: AllstarrLibraryState.State?
    /// The song or album allstarr is adding; nil when the server didn't send it.
    public var itemId: String?
    /// The original streaming item, when allstarr resolves the add to a different item.
    public var requestedItemId: String?
    /// Whether the receipt covers one song or its album.
    public var unit: AllstarrLibraryUnit?
    /// How far the add has got, from zero to one.
    public var progress: Double?
    /// The item's own Jellyfin id once it's in the library.
    public var libraryItemId: String?
    /// allstarr's plain-text explanation for the current state.
    public var reason: String?
    /// The older ids of the item and of what was asked for (see `AllstarrLibraryAddition.aliases`).
    public var aliases: [String]
    private var allowsStateInference: Bool

    /// Every id the receipt's item goes by.
    public var itemIds: [String] { ([itemId, requestedItemId].compactMap { $0 } + aliases).filter { !$0.isEmpty } }

    /// Creates a receipt as allstarr sent it. Set `allowsStateInference` to false when an unrecognized
    /// server state must stay unknown instead of being inferred from the kind.
    public init(
        id: String?, kind: AllstarrLibraryAddition.Kind?, state: AllstarrLibraryState.State?,
        itemId: String? = nil, requestedItemId: String? = nil, unit: AllstarrLibraryUnit? = nil,
        progress: Double? = nil, libraryItemId: String? = nil, reason: String? = nil,
        aliases: [String] = [], allowsStateInference: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.state = state
        self.itemId = itemId
        self.requestedItemId = requestedItemId
        self.unit = unit
        self.progress = progress
        self.libraryItemId = libraryItemId
        self.reason = reason
        self.aliases = aliases
        self.allowsStateInference = allowsStateInference
    }

    /// The state the item is in now that allstarr has answered, or nil when the answer didn't say.
    public var resultingState: AllstarrLibraryState.State? {
        if let state { return state }
        guard allowsStateInference else { return nil }
        switch kind {
        case .request?: return .requested
        case .addition?: return .adding
        case nil: return nil
        }
    }
}
