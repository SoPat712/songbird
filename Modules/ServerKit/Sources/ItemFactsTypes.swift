import Foundation
import SongbirdModels

/// Source display and streamed-song actions, classified only by the song's external flag.
public struct ItemFactsSource: Hashable, Sendable {
    /// Whether the song is streamed rather than part of the listener's own library.
    public let isExternal: Bool
    /// The displayed service or library server; nil when allstarr is disconnected.
    public let provider: AllstarrProvider?
    /// Retained-copy metadata applies only to streamed songs.
    public let keep: ItemFacts.Keep?
    /// Whether the song offers a recording-match correction.
    public let canRematch: Bool
    /// Whether Now Playing has a source label, including a kept copy with no provider.
    public let showsPlaybackSource: Bool
    /// The song plays and the server didn't say which service delivers it. `provider` is then the one it was found on.
    public let isDeliveryUnknown: Bool

    /// Resolves a source without treating a provider as evidence that a song is streamed. `origin` is the service the
    /// song's sound last came from, for one that plays from a copy: nobody reports such a play's service.
    public init(
        facts: ItemFacts?, playback: PlaybackFacts? = nil, isAllstarr: Bool,
        libraryProvider: AllstarrProvider? = nil, itemId: String? = nil, origin: AllstarrProvider? = nil
    ) {
        isExternal = facts?.isExternal == true
        keep = isExternal ? facts?.keep : nil
        canRematch = isAllstarr && isExternal
        guard isAllstarr, let facts else {
            // Before details arrive, a song outside allstarr's ext- range is the library's own.
            let isLibrarySong = isAllstarr && itemId.map { !$0.hasPrefix("ext-") } == true
            provider = isLibrarySong ? libraryProvider : nil
            showsPlaybackSource = isLibrarySong && libraryProvider != nil
            isDeliveryUnknown = false
            return
        }
        if facts.isExternal {
            // A kept copy can play without the original service in its serving route. Any other song with none named was
            // delivered by a service the server doesn't know, which makes it no song of the library.
            isDeliveryUnknown = playback != nil && playback?.provider == nil && facts.keep.state != .kept
            if let playback, !isDeliveryUnknown {
                provider = playback.provider ?? origin
            } else {
                provider = origin ?? facts.provider
            }
            showsPlaybackSource =
                playback != nil
                && (provider != nil || (keep?.state == .kept && playback?.cached == true))
        } else {
            provider = facts.provider ?? libraryProvider
            showsPlaybackSource = provider != nil
            isDeliveryUnknown = false
        }
    }
}

struct ItemFactsRecency {
    private struct Link {
        var previous: String?
        var next: String?
    }

    private let limit: Int
    private var links: [String: Link] = [:]
    private var oldest: String?
    private var newest: String?

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    var ids: [String] { Array(links.keys) }

    func contains(_ id: String) -> Bool { links[id] != nil }

    @discardableResult
    mutating func touch(_ id: String) -> String? {
        remove(id)
        links[id] = Link(previous: newest, next: nil)
        if let newest { links[newest]?.next = id }
        if oldest == nil { oldest = id }
        newest = id
        guard links.count > limit, let evicted = oldest else { return nil }
        remove(evicted)
        return evicted
    }

    mutating func remove(_ id: String) {
        guard let link = links.removeValue(forKey: id) else { return }
        if let previous = link.previous { links[previous]?.next = link.next }
        if let next = link.next { links[next]?.previous = link.previous }
        if oldest == id { oldest = link.next }
        if newest == id { newest = link.previous }
    }

    mutating func removeAll() {
        links.removeAll()
        oldest = nil
        newest = nil
    }
}

/// A song occurrence identity that changes when the queue entry changes.
public struct ItemFactsPlaybackID: Hashable {
    /// The current song's server item identifier.
    public let itemId: String?
    /// The queue entry identifying this occurrence of the song.
    public let entryId: UUID?

    /// Creates an identity for the playing song and its queue occurrence.
    public init(itemId: String?, entryId: UUID?) {
        self.itemId = itemId
        self.entryId = entryId
    }
}

/// A view request identity that never includes authorization headers.
public struct ItemFactsConnectionID: Hashable, Sendable {
    /// The signed-in account whose facts are displayed.
    public let accountId: UUID?
    /// The account's active server address.
    public let address: URL?
    /// The server user whose facts are requested.
    public let userId: String?
    /// The device whose current playback facts are requested.
    public let deviceId: String?
    /// A nonsecret revision that changes when the account replaces its credentials.
    public let credentialGeneration: UUID?
    /// The server's advertised feature snapshot.
    public let capabilities: AllstarrCapabilities?

    /// Creates a request identity from an account and its connection snapshot.
    public init(accountId: UUID?, connection: JellyfinConnection?, capabilities: AllstarrCapabilities?) {
        self.accountId = accountId
        address = connection?.baseURL
        userId = connection?.userId
        deviceId = connection?.deviceId
        credentialGeneration = connection?.credentialGeneration
        self.capabilities = capabilities
    }
}
