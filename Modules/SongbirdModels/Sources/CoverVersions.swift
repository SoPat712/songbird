import Foundation
import os

/// The newest version of each library item's cover that the server has named while the app runs.
///
/// A Jellyfin cover's address carries the item's id and, usually, a tag that changes with the picture. Every page
/// keeps the addresses it loaded, so a cover changed on the server showed on the page that was refreshed and
/// nowhere else: the playing song and Recently played kept the old one, or none, until each was refreshed by hand.
///
/// Each fresh answer from the server notes its covers here. Everything that shows a cover asks for the newest
/// address of the one it holds, and is told when one changes:
/// - an address with a tag an answer has since replaced gets the newest tag;
/// - an address without a tag, which the cover cache would keep forever, gets the tag once one is known;
/// - an item that had no cover when its page loaded gets the address once the server names one.
public final class CoverVersions: Sendable {
    public static let shared = CoverVersions()

    /// Posted, on whatever thread noted it, when a cover that something may be showing has a newer version.
    /// `isReplacement` in its user info says whether the server's own picture changed (one replaced another, or an
    /// item that had none got one) rather than a version becoming known for an address that carried none.
    public static let didChange = Notification.Name("CoverVersions.didChange")
    public static let isReplacementKey = "isReplacement"

    private struct Cover: Sendable {
        /// The newest tag an answer named, and the address it gave with it.
        var tag: String?
        var url: URL?
        /// Tags a newer one has replaced. An answer kept in memory can name one again later; it stays replaced.
        var replaced: Set<String> = []
        /// Other tags met in addresses before any answer named one: an answer's tag replaces them.
        var met: Set<String> = []
        /// Something asked for this cover when no tag was known: it is told when one is.
        var isAwaited = false
        /// Something that shows this item had no picture for it at all.
        var isLacking = false
        /// An answer said the item has no cover.
        var isMissing = false
        /// The item whose cover an answer gave this one: a song shows its album's.
        var shows: String?
    }

    private struct State: Sendable {
        var covers: [String: Cover] = [:]
        /// Addresses the server answered it has no picture at.
        var gone: Set<URL> = []
        var revision: UInt64 = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Counts the changes so far, for readers that keep what they last resolved.
    public var revision: UInt64 { state.withLock { $0.revision } }

    /// Notes that a fresh answer from the server gave no cover for an item. One named later is then a change.
    public func noteMissing(itemId: String) {
        state.withLock { state in
            var cover = state.covers[itemId] ?? Cover()
            guard cover.tag == nil, !cover.isMissing else { return }
            cover.isMissing = true
            state.covers[itemId] = cover
        }
    }

    /// Notes the cover a fresh answer from the server gave for an item.
    public func note(itemId: String, tag: String, url: URL) {
        let (changed, isReplacement) = state.withLock { state -> (Bool, Bool) in
            var cover = state.covers[itemId] ?? Cover()
            guard !cover.replaced.contains(tag) else { return (false, false) }
            var changed = cover.isAwaited
            var isReplacement = cover.isMissing
            if let old = cover.tag, old != tag {
                cover.replaced.insert(old)
                isReplacement = true
            }
            let older = cover.met.subtracting([tag])
            if !older.isEmpty {
                cover.replaced.formUnion(older)
                isReplacement = true
            }
            changed = changed || isReplacement
            cover.met = []
            cover.isAwaited = false
            cover.isMissing = false
            cover.tag = tag
            cover.url = url
            // An answer that names the address again says the picture is there.
            state.gone.remove(url)
            // A library far larger than anyone scrolls through in one sitting: start over rather than grow on.
            if state.covers.count > 50_000 { state.covers.removeAll(keepingCapacity: true) }
            state.covers[itemId] = cover
            if changed { state.revision &+= 1 }
            return (changed, isReplacement)
        }
        if changed {
            NotificationCenter.default.post(
                name: Self.didChange, object: self, userInfo: [Self.isReplacementKey: isReplacement]
            )
        }
    }

    /// Notes the cover a fresh answer gave a song when it is another item's (its album's). A copy of the song that
    /// was loaded without a cover, or without its album, then finds it by the song's own id: Tick Tock played with no
    /// cover while its album and Song details showed one.
    public func note(song itemId: String, shows url: URL) {
        guard !itemId.isEmpty, let named = Self.cover(in: url), named.itemId != itemId else { return }
        let (changed, isReplacement) = state.withLock { state -> (Bool, Bool) in
            var cover = state.covers[itemId] ?? Cover()
            guard cover.shows != named.itemId else { return (false, false) }
            // Something had no picture for this song, or was given another item's for it before. A song that only
            // waited for its answer has one: the queue waits for each of its songs, and counting those as replaced
            // loaded Home again with every new song.
            let isReplacement = cover.isLacking || cover.shows != nil
            let changed = cover.isAwaited || isReplacement
            cover.shows = named.itemId
            cover.isAwaited = false
            cover.isLacking = false
            state.covers[itemId] = cover
            if state.covers[named.itemId]?.url == nil {
                var other = state.covers[named.itemId] ?? Cover()
                other.url = url
                state.covers[named.itemId] = other
            }
            if changed { state.revision &+= 1 }
            return (changed, isReplacement)
        }
        if changed {
            NotificationCenter.default.post(
                name: Self.didChange, object: self, userInfo: [Self.isReplacementKey: isReplacement])
        }
    }

    /// Notes a cover address a fresh answer from the server gave ready-made, when it is an item's cover with a tag.
    public func note(_ url: URL) {
        guard let named = Self.cover(in: url), let tag = named.tag else { return }
        note(itemId: named.itemId, tag: tag, url: url)
    }

    /// The newest address of the cover `url` names; `url` itself when it is the newest known or isn't an item's cover.
    public func current(_ url: URL) -> URL {
        guard let named = Self.cover(in: url) else { return url }
        return state.withLock { state -> URL in
            var cover = state.covers[named.itemId] ?? Cover()
            defer { state.covers[named.itemId] = cover }
            guard let tag = named.tag else {
                if let newest = cover.tag { return Self.address(url, tag: newest) }
                cover.isAwaited = true
                return url
            }
            if let newest = cover.tag {
                return cover.replaced.contains(tag) ? Self.address(url, tag: newest) : url
            }
            cover.met.insert(tag)
            return url
        }
    }

    /// The newest address of a cover that may be nil where it was loaded, or that the server no longer has: nil
    /// unless `itemId` names an item whose cover the server has named since, or a song an answer has since given
    /// another item's cover.
    public func current(_ url: URL?, itemId: String?) -> URL? {
        if let url {
            let newest = current(url)
            if !state.withLock({ $0.gone.contains(newest) }) { return newest }
        }
        guard let itemId, !itemId.isEmpty else { return nil }
        return state.withLock { state -> URL? in
            var cover = state.covers[itemId] ?? Cover()
            if let url = cover.url, !state.gone.contains(url) { return url }
            if let other = cover.shows, let url = state.covers[other]?.url, !state.gone.contains(url) { return url }
            cover.isAwaited = true
            cover.isLacking = true
            state.covers[itemId] = cover
            return nil
        }
    }

    /// The cover a fresh answer gave a song when it is another item's, whatever address a copy of the song still
    /// holds; nil, and waited for, when no answer has. A queue keeps each song as its list gave it, so a song that has
    /// since become a library copy still holds the picture it had as a streamed one.
    public func cover(shownBy itemId: String) -> URL? {
        guard !itemId.isEmpty else { return nil }
        return state.withLock { state -> URL? in
            var cover = state.covers[itemId] ?? Cover()
            if let other = cover.shows, let url = state.covers[other]?.url, !state.gone.contains(url) { return url }
            if !cover.isAwaited {
                cover.isAwaited = true
                state.covers[itemId] = cover
            }
            return nil
        }
    }

    /// The item whose cover an address is, for a Jellyfin cover address; nil for any other.
    public static func item(in url: URL) -> String? { cover(in: url)?.itemId }

    /// Notes that the server answered that it has no picture at `url`. A queue saved before one of its songs became
    /// a library copy still names the picture the song had before; whatever holds such an address then looks for
    /// the cover by the item's id, and the player asks for its song again.
    public func noteGone(_ url: URL) {
        let isNew = state.withLock { state -> Bool in
            guard state.gone.insert(url).inserted else { return false }
            if state.gone.count > 5_000 { state.gone = [url] }
            state.revision &+= 1
            return true
        }
        if isNew {
            NotificationCenter.default.post(
                name: Self.didChange, object: self, userInfo: [Self.isReplacementKey: false])
        }
    }

    /// Whether two addresses are versions of one item's cover.
    public static func isSameCover(_ first: URL?, _ second: URL?) -> Bool {
        guard let first, let second, let one = cover(in: first), let other = cover(in: second) else { return false }
        return one.itemId == other.itemId && first.host() == second.host()
    }

    /// The item and tag in a Jellyfin cover address, `…/Items/{id}/Images/Primary?tag=…`; nil for any other address.
    static func cover(in url: URL) -> (itemId: String, tag: String?)? {
        let path = url.path(percentEncoded: false)
        guard path.hasSuffix("/Images/Primary") else { return nil }
        let parts = path.split(separator: "/")
        guard parts.count >= 4, parts[parts.count - 4] == "Items" else { return nil }
        let tag = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "tag" }?.value
        return (String(parts[parts.count - 3]), tag?.isEmpty == false ? tag : nil)
    }

    private static func address(_ url: URL, tag: String) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (components.queryItems ?? []).filter { $0.name != "tag" }
        items.append(URLQueryItem(name: "tag", value: tag))
        components.queryItems = items
        return components.url ?? url
    }
}

extension PlayableTrack {
    /// The library item a song's cover belongs to: its album, or the song itself when it has none.
    public var coverItem: String { albumId ?? id }
}
