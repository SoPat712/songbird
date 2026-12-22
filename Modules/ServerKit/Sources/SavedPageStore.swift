import Foundation

/// What a page draws when its server can't or mustn't be asked.
public enum SavedPage<Value: Sendable>: Sendable {
    /// What the page showed the last time it loaded.
    case saved(Value)
    /// Nothing was ever saved for the page: it keeps its own shape, drawn with empty placeholders.
    case placeholder

    /// The saved contents, or nil where the page draws placeholders.
    public var value: Value? {
        switch self {
        case .saved(let value): value
        case .placeholder: nil
        }
    }
}

extension SavedPage: Equatable where Value: Equatable {}

/// The last contents of the app's main pages, one file per page and account, in Application Support. Unlike
/// `ResponseCache`'s copies in Caches, iOS never removes these to make room, so Home and Library can still be drawn
/// on a plane weeks after they last loaded.
public struct SavedPageStore: Sendable {
    /// The store the app's pages use.
    public static let shared = SavedPageStore()

    /// One Codable file per account and key, replaced whole: the cache's own files and account rules, in a folder
    /// that lasts.
    let files: ResponseCache

    /// Creates a store under `directory`, or under Application Support when none is given.
    public init(directory: URL? = nil) {
        files = ResponseCache(directory: directory ?? Self.defaultDirectory, isLeftOutOfBackups: true)
    }

    /// How many artists' pages, and how many albums', are kept for each account: each one opened leaves its page,
    /// and nothing else ever took one away.
    static let pagesPerKind = 300

    private static func group(of key: String) -> ResponseCache.Group? {
        ["artist", "album"].first { key.hasPrefix("\($0):") }.map { .init(name: $0, limit: pagesPerKind) }
    }

    /// Application Support/Songbird/SavedPages on the phone. On macOS the modules are built only for the unit tests,
    /// whose made-up accounts would each leave a folder in the Mac's Application Support, which nothing empties;
    /// there the pages go to the temporary folder.
    static var defaultDirectory: URL {
        #if os(macOS)
        let base = FileManager.default.temporaryDirectory
        #else
        let base = URL.applicationSupportDirectory
        #endif
        return base.appending(path: "Songbird", directoryHint: .isDirectory)
            .appending(path: "SavedPages", directoryHint: .isDirectory)
    }

    /// What a page saved, or `.placeholder` when it saved nothing, its file can't be read, or the file was written
    /// in a shape this build doesn't know.
    public func page<Value: Decodable & Sendable>(
        _ type: Value.Type, accountID: UUID, key: String
    ) async -> SavedPage<Value> {
        guard let value = await files.load(type, accountID: accountID, key: key, group: Self.group(of: key)) else {
            return .placeholder
        }
        return .saved(value)
    }

    /// Replaces what a page saved. A signed-out account's late save is dropped.
    public func save<Value: Encodable & Sendable>(_ value: Value, accountID: UUID, key: String) async throws {
        try await files.save(value, accountID: accountID, key: key, group: Self.group(of: key))
    }

    /// Removes what was saved under one key.
    public func remove(accountID: UUID, key: String) async {
        await files.remove(accountID: accountID, key: key)
    }

    /// Removes the pages of accounts that are no longer signed in, including those left by an earlier launch.
    public func retainAccounts(_ accountIDs: Set<UUID>) async throws {
        try await files.retainAccounts(accountIDs)
    }

    /// Removes every account's saved pages; each page saves again the next time it loads.
    public func removeAll() async throws {
        try await files.removeAll()
    }

    /// Bytes held by every account's saved pages.
    public func byteCount() async -> Int64 {
        await files.byteCount()
    }
}

/// Removes a signed-out account's saved pages, as `AccountResponseCache` does for the cache's snapshots.
@MainActor
public enum SavedPageAccounts {
    private static let observer = AccountResponseCache(cache: SavedPageStore.shared.files)

    /// Starts following the signed-in accounts, and waits for a removal under way before a page reads or saves.
    public static func use(_ accounts: AccountManager) async {
        await observer.use(accounts)
    }
}
