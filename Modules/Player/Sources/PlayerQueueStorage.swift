import Foundation
import Persistence
import PlaybackEngine
import SongbirdModels

struct PlayerQueueCheckpoint: Codable, Sendable {
    let entryId: UUID?
    let position: TimeInterval
    let hasEnded: Bool
}

struct PlayerQueueStorage: Sendable {
    let database: AppDatabase

    func restore(accountId: UUID) -> PlayerSavedQueue? {
        guard let stored = try? database.setting(StoredQueue.self, forKey: "queue.\(accountId.uuidString)") else {
            return nil
        }
        let checkpoint = try? database.setting(
            PlayerQueueCheckpoint.self, forKey: "queuePosition.\(accountId.uuidString)")
        let matching = checkpoint.flatMap { $0.entryId == stored.queue.current?.id ? $0 : nil }
        return PlayerSavedQueue(
            queue: stored.queue, position: matching?.position ?? stored.position ?? 0,
            contextTracks: stored.contextTracks, hasEnded: matching?.hasEnded ?? stored.hasEnded ?? false)
    }

    func saveStructure(_ saved: PlayerSavedQueue, accountId: UUID) throws {
        try database.setSetting(
            StoredQueue(queue: saved.queue, contextTracks: saved.contextTracks),
            forKey: "queue.\(accountId.uuidString)")
    }

    func saveCheckpoint(_ checkpoint: PlayerQueueCheckpoint, accountId: UUID) throws {
        try database.setSetting(checkpoint, forKey: "queuePosition.\(accountId.uuidString)")
    }

    private struct StoredQueue: Codable {
        let queue: PlayQueue
        let contextTracks: [PlayableTrack]
        // Older snapshots embedded progress in the queue's structure.
        var position: TimeInterval? = nil
        var hasEnded: Bool? = nil
    }
}

actor PlayerQueueWriter {
    private let storage: PlayerQueueStorage
    private var pendingStructures: [UUID: PlayerSavedQueue] = [:]

    init(database: AppDatabase) {
        storage = PlayerQueueStorage(database: database)
    }

    func save(structure: PlayerSavedQueue?, checkpoint: PlayerQueueCheckpoint, accountId: UUID) {
        if let structure { pendingStructures[accountId] = structure }
        if let pending = pendingStructures[accountId] {
            do {
                try storage.saveStructure(pending, accountId: accountId)
                pendingStructures[accountId] = nil
            } catch {
                // Keep the structure for the next checkpoint before saving its position.
                return
            }
        }
        try? storage.saveCheckpoint(checkpoint, accountId: accountId)
    }
}
