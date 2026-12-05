/// The byte ranges of a stream that are already in the cache file, kept sorted and merged.
struct ByteRanges: Sendable, Equatable {
    private(set) var ranges: [Range<Int64>] = []

    mutating func insert(_ range: Range<Int64>) {
        guard !range.isEmpty else { return }
        var merged = range
        var result: [Range<Int64>] = []
        for existing in ranges {
            if existing.upperBound < merged.lowerBound || existing.lowerBound > merged.upperBound {
                result.append(existing)
            } else {
                merged = min(existing.lowerBound, merged.lowerBound)..<max(existing.upperBound, merged.upperBound)
            }
        }
        result.append(merged)
        ranges = result.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// How many bytes are available without a gap, starting at `offset`.
    func contiguousCount(from offset: Int64) -> Int64 {
        guard let range = ranges.first(where: { $0.contains(offset) }) else { return 0 }
        return range.upperBound - offset
    }

    var totalCount: Int64 {
        ranges.reduce(0) { $0 + Int64($1.count) }
    }

    /// The first missing bytes of a `length`-byte stream that end after `offset`, starting no earlier
    /// than it; when there are none, the first missing bytes from the start.
    func firstGap(after offset: Int64, length: Int64) -> Range<Int64>? {
        var gaps: [Range<Int64>] = []
        var start: Int64 = 0
        for range in ranges {
            if range.lowerBound > start, start < length { gaps.append(start..<min(range.lowerBound, length)) }
            start = max(start, range.upperBound)
        }
        if start < length { gaps.append(start..<length) }
        if let next = gaps.first(where: { $0.upperBound > offset }) {
            return max(next.lowerBound, offset)..<next.upperBound
        }
        return gaps.first
    }
}
