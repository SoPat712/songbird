import CryptoKit
import Foundation
import Observation

/// Account-scoped, disposable screen snapshots stored in the app's cache directory.
public actor ResponseCache {
    /// The cache used by library screens.
    public static let shared = ResponseCache()

    private let directory: URL
    private var activeAccounts: Set<UUID>?
    private var clearedAccounts: Set<UUID> = []

    /// Creates a cache under `directory`, or Caches/Songbird when no directory is supplied.
    public init(directory: URL? = nil) {
        self.directory = directory ?? URL.cachesDirectory.appending(path: "Songbird", directoryHint: .isDirectory)
    }

    /// Reads a successful snapshot. Missing, corrupt and incompatible snapshots are cache misses.
    public func load<Value: Decodable & Sendable>(
        _ type: Value.Type, accountID: UUID, key: String
    ) -> Value? {
        guard !clearedAccounts.contains(accountID), activeAccounts?.contains(accountID) != false,
            let data = try? Data(contentsOf: fileURL(accountID: accountID, key: key))
        else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Atomically replaces a snapshot without performing file work on the main actor.
    public func save<Value: Encodable & Sendable>(
        _ value: Value, accountID: UUID, key: String
    ) throws {
        guard !clearedAccounts.contains(accountID), activeAccounts?.contains(accountID) != false else { return }
        let file = fileURL(accountID: accountID, key: key)
        let data = try JSONEncoder().encode(value)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    /// Removes an account's snapshots and rejects late writes from its outstanding requests.
    public func clear(accountID: UUID) throws {
        clearedAccounts.insert(accountID)
        activeAccounts?.remove(accountID)
        try removeDirectory(for: accountID)
    }

    /// Removes a signed-in account's snapshots; unlike `clear`, its screens save fresh ones as they load.
    public func removeSnapshots(accountID: UUID) throws {
        try removeDirectory(for: accountID)
    }

    /// Removes signed-out accounts, including snapshots left by a previous app launch.
    public func retainAccounts(_ accountIDs: Set<UUID>) throws {
        activeAccounts = accountIDs
        clearedAccounts.subtract(accountIDs)
        for accountID in try cachedAccountIDs() where !accountIDs.contains(accountID) {
            try removeDirectory(for: accountID)
        }
    }

    /// Bytes held by every account's snapshots.
    public func byteCount() -> Int64 {
        guard
            let files = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
            )
        else { return 0 }
        var bytes: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true
            else { continue }
            bytes += Int64(values.fileSize ?? 0)
        }
        return bytes
    }

    /// Removes every account's snapshots; screens save fresh ones the next time they load.
    public func removeAll() throws {
        for accountID in try cachedAccountIDs() {
            try removeDirectory(for: accountID)
        }
    }

    private func fileURL(accountID: UUID, key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: accountID.uuidString, directoryHint: .isDirectory)
            .appending(path: "v1-\(digest).json")
    }

    private func cachedAccountIDs() throws -> [UUID] {
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
    }

    private func removeDirectory(for accountID: UUID) throws {
        let folder = directory.appending(path: accountID.uuidString, directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: folder)
        }
    }
}

/// Keeps response snapshots scoped to signed-in accounts without depending on a screen's lifetime.
@MainActor
public final class AccountResponseCache {
    /// The account observer used by library screens.
    public static let shared = AccountResponseCache()

    private let cache: ResponseCache
    private weak var accounts: AccountManager?
    private var synchronization: Task<Void, Never>?
    private var observationID = UUID()
    private var synchronizedAccounts: Set<UUID>?

    /// Creates an account observer for a cache.
    public init(cache: ResponseCache = .shared) {
        self.cache = cache
    }

    /// Starts observing account membership independently of any browsing screen's lifetime.
    public func track(_ accounts: AccountManager) {
        if self.accounts !== accounts {
            self.accounts = accounts
            synchronizedAccounts = nil
            observationID = UUID()
            observe(observationID)
        } else if accounts.isLoaded, synchronizedAccounts != Set(accounts.accounts.map(\.id)) {
            observationID = UUID()
            observe(observationID)
        }
    }

    /// Starts observing sign-out and waits for pending account cleanup before reading or writing.
    public func use(_ accounts: AccountManager) async {
        track(accounts)
        await synchronization?.value
    }

    private func observe(_ id: UUID) {
        guard id == observationID, let accounts else { return }
        let state = withObservationTracking {
            (accounts.isLoaded, Set(accounts.accounts.map(\.id)))
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe(id) }
        }
        guard state.0, synchronizedAccounts != state.1 else { return }
        synchronizedAccounts = state.1
        let previous = synchronization
        synchronization = Task { [cache] in
            await previous?.value
            try? await cache.retainAccounts(state.1)
        }
    }
}
