import CastKit
import Foundation

/// The media and volume operations used by the remote playback transport.
protocol CastPlaybackSession: Sendable {
    func loadQueue(_ items: [CastQueueItem], startIndex: Int, currentTime: TimeInterval) async throws
    func insertQueueItems(_ items: [CastQueueItem], before itemID: Int?) async throws
    func removeQueueItems(_ itemIDs: [Int]) async throws
    func queueItemIDs() async throws -> [Int]
    func play() async throws
    func pause() async throws
    func seek(to time: TimeInterval, resumeState: CastSeekResumeState?) async throws
    func stop() async throws
    func setStreamVolume(_ level: Double) async throws
    func setVolume(_ level: Double) async throws
    func mediaStatuses() async -> AsyncStream<CastMediaStatus?>
    func receiverStatuses() async -> AsyncStream<CastReceiverStatus>
}

extension CastSession: CastPlaybackSession {}
