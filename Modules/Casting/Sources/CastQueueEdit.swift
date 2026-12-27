import Foundation

/// What turns the songs a receiver still has ahead into the wanted ones, without touching the song it plays.
struct CastQueueEdit: Equatable {
    struct Insertion: Equatable {
        let entries: [UUID]
        /// The song they go before; nil adds them at the end.
        let before: UUID?
    }

    /// How many songs one message carries: more could pass the 64 KB a Cast message may have.
    static let batch = 10
    /// The receiver gets no more once it has this many ahead.
    static let most = 20

    private(set) var insertions: [Insertion] = []
    private(set) var removals: Set<UUID> = []

    /// Whether the receiver only gets more songs after its last one.
    var onlyAppends: Bool { removals.isEmpty && insertions.allSatisfy { $0.before == nil } }

    /// Nil when there is nothing to change for now.
    init?(ahead: [UUID], wanted: [UUID]) {
        if wanted.starts(with: ahead) {
            let more = wanted.dropFirst(ahead.count).prefix(Self.batch)
            guard ahead.count < Self.most, !more.isEmpty else { return nil }
            insertions = [Insertion(entries: Array(more), before: nil)]
            return
        }
        // As far as the receiver knows the songs already, so one new song doesn't cost it the last one.
        let known = Set(ahead)
        let reach = (wanted.lastIndex(where: known.contains) ?? -1) + 1
        let target = wanted.prefix(min(max(reach, Self.batch), Self.most))
        var added: Set<UUID> = []
        for change in target.difference(from: ahead) {
            switch change {
            case .insert(_, let entry, _): added.insert(entry)
            case .remove(_, let entry, _): removals.insert(entry)
            }
        }
        var run: [UUID] = []
        func close(before entry: UUID?) {
            for start in stride(from: 0, to: run.count, by: Self.batch) {
                insertions.append(Insertion(entries: Array(run[start...].prefix(Self.batch)), before: entry))
            }
            run = []
        }
        for entry in target {
            if added.contains(entry) { run.append(entry) } else { close(before: entry) }
        }
        close(before: nil)
    }
}
