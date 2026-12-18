import Foundation

/// Notices downloads that stopped receiving bytes partway while they should be running. A server that stops sending,
/// or a connection that died without the phone noticing, can hold a transfer open for a long time while the
/// background session keeps waiting on it; stopping it and picking up from its resume data gets it moving again.
///
/// It works from each task's own byte count rather than from progress callbacks, so time the app spent suspended,
/// when callbacks wait but the system keeps downloading, never looks like a stall.
struct DownloadStallWatch: Sendable {
    /// Checks in a row without a new byte before a download counts as stalled.
    let quietChecks: Int
    /// The same for a download that hasn't received its first byte: longer, since a converted copy is made before
    /// the server sends any of it.
    let idleChecks: Int
    private var samples: [Int: Sample] = [:]

    private struct Sample: Sendable {
        var bytes: Int64
        var quiet: Int
    }

    init(quietChecks: Int = 4, idleChecks: Int? = nil) {
        self.quietChecks = max(1, quietChecks)
        self.idleChecks = max(self.quietChecks, idleChecks ?? self.quietChecks * 2)
    }

    /// Records each running task's received bytes, keyed by task identifier, and returns the tasks whose count
    /// hasn't moved for `quietChecks` checks in a row, which are then forgotten. Tasks missing from `running` are
    /// forgotten too, so one that pauses and later runs again starts counting afresh.
    mutating func check(_ running: [Int: Int64]) -> [Int] {
        var next: [Int: Sample] = [:]
        var stalled: [Int] = []
        for (task, bytes) in running {
            var sample = Sample(bytes: bytes, quiet: 0)
            if let previous = samples[task], previous.bytes == bytes { sample.quiet = previous.quiet + 1 }
            if sample.quiet >= (bytes > 0 ? quietChecks : idleChecks) {
                stalled.append(task)
            } else {
                next[task] = sample
            }
        }
        samples = next
        return stalled.sorted()
    }

    /// Forgets every count, for when transfers pause: a paused download isn't a stalled one.
    mutating func reset() {
        samples = [:]
    }
}
