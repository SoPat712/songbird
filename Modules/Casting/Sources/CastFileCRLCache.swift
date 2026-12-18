import CastKit
import Foundation
import Synchronization

/// Persists public, signed revocation data; the verifier revalidates every loaded bundle.
final class CastFileCRLCache: CastCRLCache {
    private struct Entry: Codable, Sendable {
        let bundle: Data
        let issuedAt: Date
    }

    private let fileURL: URL
    private let entry: Mutex<Entry?>

    /// Loads the cache once. Construct on a connection worker, away from the main actor.
    init(fileURL: URL) {
        self.fileURL = fileURL
        let saved = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
        entry = Mutex(saved.flatMap { $0.issuedAt.timeIntervalSince1970.isFinite && !$0.bundle.isEmpty ? $0 : nil })
    }

    func load() -> Data? { entry.withLock { $0?.bundle } }

    func store(_ bundle: Data, issuedAt: Date) {
        guard !bundle.isEmpty, issuedAt.timeIntervalSince1970.isFinite else { return }
        entry.withLock { saved in
            guard saved.map({ $0.issuedAt < issuedAt }) ?? true else { return }
            let updated = Entry(bundle: bundle, issuedAt: issuedAt)
            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(updated).write(to: fileURL, options: .atomic)
            } catch {
                // Retain the freshest public bundle in memory if storage is unavailable.
            }
            saved = updated
        }
    }
}
