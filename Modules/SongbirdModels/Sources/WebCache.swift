import Foundation
import Synchronization

/// The system's cache of web answers, kept in memory and never on disk.
///
/// The system's own keeps each answer in a plain file together with the request it was for: the listener's
/// sign-in token in the request's headers, and the answer to signing in itself, long after signing out. Tokens
/// belong in the keychain alone. Nothing is given up for it: servers name no lifetime for their answers, so a saved
/// one was never used again, and covers, icons and pages are kept by caches of the app's own.
public enum WebCache {
    private static let isInMemory = Mutex(false)
    private static let savedNames = ["Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData"]

    /// Called once at launch, before the first request: a session takes the cache that is shared when it is made.
    /// Later calls do nothing.
    public static func keepOffDisk() {
        let isFirst = isInMemory.withLock { isInMemory -> Bool in
            defer { isInMemory = true }
            return !isInMemory
        }
        guard isFirst else { return }
        URLCache.shared = makeCache()
        guard let identifier = Bundle.main.bundleIdentifier else { return }
        removeSavedAnswers(in: .cachesDirectory.appending(path: identifier, directoryHint: .isDirectory))
    }

    static func makeCache() -> URLCache {
        URLCache(memoryCapacity: 4 * 1_024 * 1_024, diskCapacity: 0)
    }

    /// Removes what earlier versions of the app left in the system's cache; its folder holds other caches too.
    static func removeSavedAnswers(in folder: URL) {
        for name in savedNames {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }
}
