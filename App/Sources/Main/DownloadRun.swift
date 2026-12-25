/// How far a run of downloads is: the songs it began with and those queued since, against the ones still to come.
struct DownloadRun: Equatable, Sendable {
    private(set) var total: Int
    private(set) var left: Int

    init(total: Int = 0, left: Int = 0) {
        self.total = max(total, left)
        self.left = left
    }

    /// Takes the queue's present length. An empty queue ends the run, so the next one starts from nothing.
    mutating func update(left now: Int) {
        guard now > 0 else {
            self = DownloadRun()
            return
        }
        if now > left { total += now - left }
        left = now
    }

    var fraction: Double { total == 0 ? 0 : Double(total - left) / Double(total) }
}
