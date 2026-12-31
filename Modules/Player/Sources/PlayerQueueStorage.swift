import Foundation
import Persistence
import PlaybackEngine
import SongbirdModels

struct PlayerQueueCheckpoint: Codable, Sendable {
    let entryId: UUID?
    let position: TimeInterval
    let hasEnded: Bool
    var heardAt: Date? = nil
}

struct PlayerQueueStorage: Sendable {
    let database: AppDatabase

    func restore(accountId: UUID) -> PlayerSavedQueue? {
        #if DEBUG
        if let queue = debugQueueFile(accountId: accountId) { return queue }
        #endif
        return stored(accountId: accountId)
    }

    func stored(accountId: UUID) -> PlayerSavedQueue? {
        guard let stored = try? database.setting(StoredQueue.self, forKey: "queue.\(accountId.uuidString)") else {
            return nil
        }
        let checkpoint = try? database.setting(
            PlayerQueueCheckpoint.self, forKey: "queuePosition.\(accountId.uuidString)")
        let matching = checkpoint.flatMap { $0.entryId == stored.queue.current?.id ? $0 : nil }
        return PlayerSavedQueue(
            queue: stored.queue, position: matching?.position ?? stored.position ?? 0,
            contextTracks: stored.contextTracks, hasEnded: matching?.hasEnded ?? stored.hasEnded ?? false,
            clearedAs: stored.clearedAs, heardAt: matching?.heardAt)
    }

    func saveStructure(_ saved: PlayerSavedQueue, accountId: UUID) throws {
        try database.setSetting(
            StoredQueue(queue: saved.queue, contextTracks: saved.contextTracks, clearedAs: saved.clearedAs),
            forKey: "queue.\(accountId.uuidString)")
    }

    func saveCheckpoint(_ checkpoint: PlayerQueueCheckpoint, accountId: UUID) throws {
        try database.setSetting(checkpoint, forKey: "queuePosition.\(accountId.uuidString)")
    }

    func earlierQueues(accountId: UUID) -> [EarlierQueue] {
        let summaries = (try? database.earlierQueueSummaries(accountId: accountId)) ?? []
        return summaries.compactMap { try? JSONDecoder().decode(EarlierQueue.self, from: $0) }
    }

    func earlierQueue(id: UUID) -> PlayerSavedQueue? {
        guard let data = try? database.earlierQueue(id: id),
            let stored = try? JSONDecoder().decode(StoredEarlierQueue.self, from: data)
        else { return nil }
        return PlayerSavedQueue(
            queue: stored.queue, position: stored.position, contextTracks: stored.queue.contextTracks,
            hasEnded: stored.hasEnded, clearedAs: stored.clearedAs)
    }

    /// Keeps the queue among the earlier ones if it is worth it.
    func keep(_ saved: PlayerSavedQueue, id: UUID, accountId: UUID) throws {
        guard let earlier = EarlierQueue(saved, id: id) else { return }
        let encoder = JSONEncoder()
        try database.saveEarlierQueue(
            EarlierQueueRecord(
                id: id, accountId: accountId, source: earlier.source, stoppedAt: earlier.stoppedAt,
                summary: encoder.encode(earlier),
                queue: encoder.encode(
                    StoredEarlierQueue(
                        queue: saved.queue, position: saved.position, hasEnded: saved.hasEnded,
                        clearedAs: saved.clearedAs))),
            // What was queued after Clear doesn't take the place of the album or playlist Clear took away.
            sparing: saved.clearedAs)
    }

    #if DEBUG
    /// `-SongbirdDebugQueueFile keep` writes the listener's queue to a file as the app starts, and
    /// `-SongbirdDebugQueueFile restore` puts it back and removes the file, so a test on someone's own device can play
    /// other songs in between.
    private func debugQueueFile(accountId: UUID) -> PlayerSavedQueue? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-SongbirdDebugQueueFile"), arguments.indices.contains(flag + 1)
        else { return nil }
        let file = URL.cachesDirectory.appending(path: "DebugQueue.json")
        switch arguments[flag + 1] {
        case "keep":
            guard let saved = stored(accountId: accountId) else { return nil }
            let copy = StoredQueue(
                queue: saved.queue, contextTracks: saved.contextTracks, position: saved.position,
                hasEnded: saved.hasEnded)
            try? JSONEncoder().encode(copy).write(to: file, options: .atomic)
            return saved
        case "restore":
            guard let data = try? Data(contentsOf: file),
                let copy = try? JSONDecoder().decode(StoredQueue.self, from: data)
            else { return nil }
            let saved = PlayerSavedQueue(
                queue: copy.queue, position: copy.position ?? 0, contextTracks: copy.contextTracks,
                hasEnded: copy.hasEnded ?? false)
            let checkpoint = PlayerQueueCheckpoint(
                entryId: saved.queue.current?.id, position: saved.position, hasEnded: saved.hasEnded)
            do {
                try saveStructure(saved, accountId: accountId)
                try saveCheckpoint(checkpoint, accountId: accountId)
                try FileManager.default.removeItem(at: file)
            } catch { return nil }
            return saved
        default: return nil
        }
    }
    #endif

    private struct StoredQueue: Codable {
        let queue: PlayQueue
        let contextTracks: [PlayableTrack]
        // Older snapshots embedded progress in the queue's structure.
        var position: TimeInterval? = nil
        var hasEnded: Bool? = nil
        var clearedAs: UUID? = nil
    }

    private struct StoredEarlierQueue: Codable {
        let queue: PlayQueue
        let position: TimeInterval
        let hasEnded: Bool
        let clearedAs: UUID?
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

    /// Keeps `saved` as the newest earlier queue, or the one last saved for the account when there is none, and drops the
    /// one brought back for it. Returns the account's earlier queues.
    func keep(_ saved: PlayerSavedQueue?, id: UUID, broughtBack: UUID?, accountId: UUID) -> [EarlierQueue] {
        if let broughtBack { try? storage.database.deleteEarlierQueue(id: broughtBack) }
        if let saved = saved ?? storage.stored(accountId: accountId) {
            try? storage.keep(saved, id: id, accountId: accountId)
        }
        return earlierQueues(accountId: accountId)
    }

    func delete(earlier: UUID, accountId: UUID) -> [EarlierQueue] {
        try? storage.database.deleteEarlierQueue(id: earlier)
        return earlierQueues(accountId: accountId)
    }

    func earlierQueues(accountId: UUID) -> [EarlierQueue] { storage.earlierQueues(accountId: accountId) }

    func earlierQueue(id: UUID) -> PlayerSavedQueue? { storage.earlierQueue(id: id) }
}
