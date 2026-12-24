import AVFAudio
import Foundation
import OSLog
import Synchronization

struct ProgressiveConversion: Sendable {
    struct Result {
        let status: AVAudioConverterOutputStatus
        let error: NSError?
    }

    typealias Convert = @Sendable (AVAudioConverter, AVAudioPCMBuffer, @escaping AVAudioConverterInputBlock) -> Result

    let convert: Convert
    /// Shared by every song that converts this way, so the app's songs all count together.
    let stuck: StuckConverters

    init(stuck: StuckConverters = StuckConverters(), convert: @escaping Convert) {
        self.stuck = stuck
        self.convert = convert
    }

    static let live = ProgressiveConversion { converter, output, input in
        var error: NSError?
        let status = converter.convert(to: output, error: &error, withInputFrom: input)
        return Result(status: status, error: error)
    }
}

/// Counts the conversions given up on whose thread is still inside Core Audio, over all songs.
///
/// Each one keeps a processor core busy until it returns or the app ends. That warms the iPhone and drains it, and iOS
/// can end an app that works that hard in the background, which stops the music for good. So only a few may be left
/// behind for another converter to take over at once. Past the limit a song whose converter gets stuck waits for it as
/// long as for a slow server, then fails and is loaded once more by the player: the audio decoded before plays on
/// meanwhile, and the converter may still come back. Every song may always start its first converter, because one that
/// works is worth more to the listener than the cores.
///
/// The threads are left alone: one that was stopped could hold a lock the app needs, and only a thread itself can lower
/// its own priority safely.
final class StuckConverters: Sendable {
    static let limit = 2

    private struct Counts {
        var running = 0
        var total = 0
    }

    private static let logger = Logger(subsystem: "me.joshpatra.songbird", category: "stream")
    private let counts = Mutex(Counts())

    /// How many run now.
    var running: Int { counts.withLock { $0.running } }
    /// How many there have been, those that came back included.
    var total: Int { counts.withLock { $0.total } }
    /// Whether another converter may take over from one that gets stuck now.
    var hasRoom: Bool { running < Self.limit }

    /// Counts a conversion that another converter takes over from, unless too many run already.
    func addIfRoom() -> Bool {
        let counts: Counts? = counts.withLock { counts in
            guard counts.running < Self.limit else { return nil }
            counts.running += 1
            counts.total += 1
            return counts
        }
        guard let counts else { return false }
        log("converter-stuck", counts)
        return true
    }

    /// Counts a conversion given up on together with its song.
    func add() {
        let counts = counts.withLock { counts in
            counts.running += 1
            counts.total += 1
            return counts
        }
        log("converter-stuck", counts)
    }

    /// A conversion that was given up on has come back, and its thread is free.
    func returned() {
        let counts = counts.withLock { counts in
            counts.running -= 1
            return counts
        }
        log("converter-returned", counts)
    }

    private func log(_ event: String, _ counts: Counts) {
        Self.logger.error(
            "event=\(event, privacy: .public) running=\(counts.running) total=\(counts.total) limit=\(Self.limit)")
    }
}

// Confined to the stream's decoding queue, including each converter input callback.
final class ProgressiveConverterInputs {
    private var retained: [AVAudioCompressedBuffer] = []

    func withBuffers<Result>(_ convert: (_ retain: @escaping (AVAudioCompressedBuffer) -> Void) -> Result) -> Result {
        var supplied: [AVAudioCompressedBuffer] = []
        let result = convert { supplied.append($0) }
        // A converter can carry unused input into its next call. Keep that input through the call
        // that requests its replacement, and every buffer supplied while that call spans packets.
        withExtendedLifetime(retained) {}
        if !supplied.isEmpty { retained = supplied }
        return result
    }
}
