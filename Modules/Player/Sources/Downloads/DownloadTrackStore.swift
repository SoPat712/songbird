import SongbirdModels
import Foundation
import Synchronization

struct DownloadTrackKey: Hashable, Sendable {
    let accountId: UUID
    let itemId: String
}

final class DownloadTrackStore: Sendable {
    private struct State: Sendable {
        var tracks: [DownloadTrackKey: PlayableTrack] = [:]
        var revisions: [UUID: UInt64] = [:]
    }

    private let values = Mutex(State())

    subscript(key: DownloadTrackKey) -> PlayableTrack? {
        get { values.withLock { $0.tracks[key] } }
        set {
            values.withLock {
                guard $0.tracks[key] != newValue else { return }
                $0.tracks[key] = newValue
                $0.revisions[key.accountId, default: 0] &+= 1
            }
        }
    }

    func revision(accountId: UUID) -> UInt64 {
        values.withLock { $0.revisions[accountId, default: 0] }
    }

    func tracks(accountId: UUID, itemIds: [String]) -> [PlayableTrack] {
        values.withLock { values in
            itemIds.compactMap { values.tracks[DownloadTrackKey(accountId: accountId, itemId: $0)] }
        }
    }
}
