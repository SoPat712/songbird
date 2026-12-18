import Foundation
import ServerKit
import SongbirdModels

/// A list page's saved rows and the server's count of the whole list.
struct SavedList<Item: Sendable>: Sendable {
    var items: [Item]
    var total: Int
}

extension SavedList: Equatable where Item: Equatable {}

private struct SavedListSnapshot<Item: Codable & Sendable>: Codable, Sendable {
    let items: [Item]
    let total: Int
}

/// What Home and the Library pages keep of each successful load, and read back when the server can't or mustn't be
/// asked (`SavedPageStore`). The same snapshot shapes as the cache's, so one conversion serves both.
@MainActor
enum SavedPages {
    /// The most rows of one list that are saved. A list is saved again as more of it loads, so a library of many
    /// thousand songs would otherwise rewrite megabytes for every page scrolled past.
    static let longestListSaved = 2_000

    /// A page's key among its account's saved pages. The chosen music libraries are part of it, so a list saved
    /// under another choice of libraries is never shown as this one's.
    static func key(_ page: String, libraries: [String]?) -> String {
        guard let libraries, !libraries.isEmpty else { return page }
        return page + "|libraries=" + libraries.sorted().joined(separator: ",")
    }

    /// Starts removing signed-out accounts' saved pages; pages call it before they read or save.
    static func use(_ accounts: AccountManager) async {
        await SavedPageAccounts.use(accounts)
    }

    static func save<Value: ResponseCacheable>(
        _ value: Value, accountID: UUID?, key: String, store: SavedPageStore = .shared
    ) async {
        guard let accountID, !Task.isCancelled else { return }
        try? await store.save(value.snapshot, accountID: accountID, key: key)
    }

    static func page<Value: ResponseCacheable>(
        _ type: Value.Type, accountID: UUID?, key: String, store: SavedPageStore = .shared
    ) async -> SavedPage<Value> {
        guard let accountID,
            let snapshot = await store.page(Value.Snapshot.self, accountID: accountID, key: key).value
        else {
            return .placeholder
        }
        return .saved(Value(snapshot: snapshot))
    }

    /// Saves a list's rows from its first one on, as many as `longestListSaved`, with the server's count of the whole
    /// list. Where `items` is only the start of the list, the rows saved earlier that lie past it are kept after
    /// it: a list scrolled to its end once isn't cut back to its first page by the next visit, which loads only
    /// that page.
    static func saveList<Item: ResponseCacheable & Identifiable>(
        _ items: [Item], total: Int, accountID: UUID?, key: String, store: SavedPageStore = .shared
    ) async {
        guard let accountID, !Task.isCancelled else { return }
        var rows = items
        if items.count < min(total, longestListSaved),
            let earlier = await list(Item.self, accountID: accountID, key: key, store: store).value
        {
            let fresh = Set(items.map(\.id))
            rows.append(contentsOf: earlier.items.filter { !fresh.contains($0.id) })
        }
        // Never more rows than the list now has on the server.
        let kept = rows.prefix(min(max(total, items.count), longestListSaved)).map(\.snapshot)
        try? await store.save(SavedListSnapshot(items: kept, total: total), accountID: accountID, key: key)
    }

    static func list<Item: ResponseCacheable>(
        _ type: Item.Type, accountID: UUID?, key: String, store: SavedPageStore = .shared
    ) async -> SavedPage<SavedList<Item>> {
        guard let accountID,
            let snapshot = await store.page(
                SavedListSnapshot<Item.Snapshot>.self, accountID: accountID, key: key
            ).value
        else {
            return .placeholder
        }
        return .saved(SavedList(items: snapshot.items.map { Item(snapshot: $0) }, total: snapshot.total))
    }

    /// Saves a page whose snapshot is its own Codable type, such as the Library's counts.
    static func saveSnapshot<Value: Codable & Sendable>(
        _ value: Value, accountID: UUID?, key: String, store: SavedPageStore = .shared
    ) async {
        guard let accountID, !Task.isCancelled else { return }
        try? await store.save(value, accountID: accountID, key: key)
    }

    static func snapshot<Value: Codable & Sendable>(
        _ type: Value.Type, accountID: UUID?, key: String, store: SavedPageStore = .shared
    ) async -> SavedPage<Value> {
        guard let accountID else { return .placeholder }
        return await store.page(type, accountID: accountID, key: key)
    }
}
