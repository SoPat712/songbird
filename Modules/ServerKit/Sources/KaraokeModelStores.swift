import CryptoKit
import Foundation

/// Retains one download session for each listener's server, including while Settings is closed.
@MainActor
public final class KaraokeModelStores {
    /// The application's retained model downloads.
    public static let shared = KaraokeModelStores()
    private static let backgroundPrefix = (Bundle.main.bundleIdentifier ?? "me.joshpatra.songbird") + ".karaoke-model."
    private var stores: [String: KaraokeModelStore] = [:]

    private init() {}

    /// Uses server identity rather than its current LAN or remote address to scope stored models.
    public func store(accountID: UUID, serverID: String) -> KaraokeModelStore {
        let digest = SHA256.hash(data: Data(serverID.utf8)).map { String(format: "%02x", $0) }.joined()
        return store(scope: accountID.uuidString + "-" + digest)
    }

    /// Reattaches only sessions whose persisted transfer records show a previous opt-in.
    public func restoreBackgroundSessions() async {
        let directory = Self.libraryDirectory.appending(path: "Accounts", directoryHint: .isDirectory)
        let scopes = await Task.detached(priority: .utility) {
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))?
                .filter {
                    FileManager.default.fileExists(
                        atPath: $0.appending(path: "Transfer/pending.json").path(percentEncoded: false))
                }
                .map(\.lastPathComponent) ?? []
        }.value
        for scope in scopes where Self.isScope(scope) { await store(scope: scope).restore() }
    }

    /// Routes the system's completion to the matching session and waits for persisted installation events.
    @discardableResult
    public func handleBackgroundEvents(
        identifier: String, completion: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        guard identifier.hasPrefix(Self.backgroundPrefix) else { return false }
        let scope = String(identifier.dropFirst(Self.backgroundPrefix.count))
        guard Self.isScope(scope) else { return false }
        let store = store(scope: scope)
        Task { await store.handleBackgroundEvents(completion: completion) }
        return true
    }

    /// Reads a committed compiled model before the app constructs its first audio graph.
    public nonisolated static func installedModelForLaunch() async -> InstalledKaraokeModel? {
        await Task.detached(priority: .utility) { () -> InstalledKaraokeModel? in
            let root = libraryDirectory.standardizedFileURL.resolvingSymlinksInPath()
            guard let data = try? Data(contentsOf: root.appending(path: "active.json")),
                let active = try? JSONDecoder().decode(InstalledKaraokeModel.self, from: data)
            else { return nil }
            let directory = active.compiledURL.deletingLastPathComponent().deletingLastPathComponent()
                .standardizedFileURL.resolvingSymlinksInPath()
            guard
                directory.deletingLastPathComponent() == root.appending(path: "Accounts", directoryHint: .isDirectory),
                isScope(directory.lastPathComponent)
            else { return nil }
            // The installed record is authoritative if an update committed just before a process exit.
            return try? KaraokeModelInstaller.installed(in: directory)
        }.value
    }

    private nonisolated static var libraryDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Karaoke", directoryHint: .isDirectory)
    }

    private nonisolated static func isScope(_ scope: String) -> Bool {
        let parts = scope.split(separator: "-")
        guard scope.count == 101, parts.count == 6, UUID(uuidString: String(scope.prefix(36))) != nil else {
            return false
        }
        return scope.suffix(64).allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    private func store(scope: String) -> KaraokeModelStore {
        if let store = stores[scope] { return store }
        let root = Self.libraryDirectory
        let directory = root.appending(path: "Accounts/\(scope)", directoryHint: .isDirectory)
        let transport = KaraokeModelDownload(
            identifier: Self.backgroundPrefix + scope,
            directory: directory.appending(path: "Transfer", directoryHint: .isDirectory)
        )
        let store = KaraokeModelStore(directory: directory, downloader: transport, libraryDirectory: root)
        stores[scope] = store
        return store
    }
}
