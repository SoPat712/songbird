import Testing

struct SearchStartSamplingTests {
    @Test func pagesNeverOverlapOrRunPastTheEnd() {
        var generator = SamplingGenerator(seed: 7)
        for total in 12...400 {
            let offsets = SearchStartSampling.offsets(total: total, pages: 4, size: 3, using: &generator)
            #expect(offsets.count == 4)
            #expect(offsets == offsets.sorted())
            #expect(zip(offsets, offsets.dropFirst()).allSatisfy { $1 - $0 >= 3 })
            #expect(offsets.allSatisfy { $0 >= 0 && $0 + 3 <= total })
        }
    }

    @Test func aSmallLibraryGetsAsManyPagesAsFit() {
        var generator = SamplingGenerator(seed: 1)
        #expect(SearchStartSampling.offsets(total: 12, pages: 4, size: 3, using: &generator) == [0, 3, 6, 9])
        let two = SearchStartSampling.offsets(total: 7, pages: 4, size: 3, using: &generator)
        #expect(two.count == 2)
        #expect(zip(two, two.dropFirst()).allSatisfy { $1 - $0 >= 3 })
        #expect(two.allSatisfy { $0 >= 0 && $0 + 3 <= 7 })
        #expect(SearchStartSampling.offsets(total: 2, pages: 4, size: 3, using: &generator).isEmpty)
        #expect(SearchStartSampling.offsets(total: 0, pages: 4, size: 3, using: &generator).isEmpty)
    }

    @Test func nothingIsAskedForWithoutPagesOrASize() {
        var generator = SamplingGenerator(seed: 1)
        #expect(SearchStartSampling.offsets(total: 50, pages: 0, size: 3, using: &generator).isEmpty)
        #expect(SearchStartSampling.offsets(total: 50, pages: 4, size: 0, using: &generator).isEmpty)
        #expect(SearchStartSampling.offsets(total: -5, pages: 4, size: 3, using: &generator).isEmpty)
    }

    @Test func pagesComeFromDifferentPlacesEachTime() {
        let draws = Set(
            (1...20).map { seed -> [Int] in
                var generator = SamplingGenerator(seed: UInt64(seed))
                return SearchStartSampling.offsets(total: 1_000, pages: 4, size: 3, using: &generator)
            })
        #expect(draws.count > 1)
    }

    @Test func decadesStartWithTheCurrentOne() {
        #expect(SearchStartSampling.decades(until: 2026) == [2020, 2010, 2000, 1990, 1980, 1970, 1960, 1950])
        #expect(SearchStartSampling.decades(until: 2030).first == 2030)
    }

    @Test func genresThatSayNothingAreLeftOut() {
        var generator = SamplingGenerator(seed: 3)
        #expect(SearchStartSampling.pick(["<Unknown>", "Folk"], count: 12, using: &generator) == ["Folk"])
    }

    @Test func genresAreTrimmedAndListedOnce() {
        var generator = SamplingGenerator(seed: 3)
        let picked = SearchStartSampling.pick(
            ["  Ambient ", "ambient", "", "   ", "Folk", "FOLK", "Soundtrack\n"], count: 12, using: &generator
        )
        #expect(picked.sorted() == ["Ambient", "Folk", "Soundtrack"])
    }

    @Test func noMoreGenresThanAskedFor() {
        let names = (1...30).map { "Genre \($0)" }
        var generator = SamplingGenerator(seed: 5)
        let picked = SearchStartSampling.pick(names, count: 12, using: &generator)
        #expect(picked.count == 12)
        #expect(Set(picked).count == 12)
        #expect(Set(picked).isSubset(of: Set(names)))
        #expect(SearchStartSampling.pick(names, count: 0, using: &generator).isEmpty)
    }

    @Test func genresAreDrawnAtRandom() {
        let names = (1...30).map { "Genre \($0)" }
        let draws = Set(
            (1...20).map { seed -> [String] in
                var generator = SamplingGenerator(seed: UInt64(seed))
                return SearchStartSampling.pick(names, count: 12, using: &generator)
            })
        #expect(draws.count > 1)
    }

    @Test func aSmallLibraryIsShownWhole() async throws {
        let calls = SamplingCalls()
        let exact = try await SearchStartSampling.items(
            page: exactList(7),
            counted: {
                await calls.add()
                return 7
            })
        let openEnded = try await SearchStartSampling.items(
            page: openEndedList(5),
            counted: {
                await calls.add()
                return 5
            })
        let none = try await SearchStartSampling.items(page: exactList(0))
        let asked = await calls.count
        #expect(exact.map(\.id).sorted() == Array(0..<7))
        #expect(openEnded.map(\.id).sorted() == Array(0..<5))
        #expect(none.isEmpty)
        #expect(asked == 0)
    }

    @Test func aLargeLibraryGivesTwelveDifferentItems() async throws {
        let rows = try await SearchStartSampling.items(page: exactList(500))
        #expect(rows.count == 12)
        #expect(Set(rows.map(\.id)).count == 12)
        #expect(rows.allSatisfy { (0..<500).contains($0.id) })
    }

    @Test func aServerThatOnlySaysMoreFollowIsAskedForItsSize() async throws {
        let calls = SamplingCalls()
        let rows = try await SearchStartSampling.items(
            page: openEndedList(300),
            counted: {
                await calls.add()
                return 300
            })
        let asked = await calls.count
        #expect(asked == 1)
        #expect(rows.count == 12)
        #expect(Set(rows.map(\.id)).count == 12)
    }

    @Test func withoutItsSizeThatServerGivesItsFirstPage() async throws {
        let rows = try await SearchStartSampling.items(page: openEndedList(300))
        #expect(rows.map(\.id).sorted() == Array(0..<12))
    }
}

private struct SamplingRow: Identifiable, Sendable {
    let id: Int
}

private typealias SamplingPage = @Sendable (Int, Int) async throws -> (items: [SamplingRow], total: Int)

/// A list that says how long it is, as Jellyfin's do.
private func exactList(_ size: Int) -> SamplingPage {
    { startIndex, limit in
        (items: samplingRows(from: startIndex, limit: limit, of: size), total: size)
    }
}

/// A list that says only whether more follow the page, as Subsonic's albums do.
private func openEndedList(_ size: Int) -> SamplingPage {
    { startIndex, limit in
        let items = samplingRows(from: startIndex, limit: limit, of: size)
        return (items: items, total: startIndex + items.count + (items.count == limit ? 1 : 0))
    }
}

private func samplingRows(from startIndex: Int, limit: Int, of size: Int) -> [SamplingRow] {
    let end = min(size, startIndex + limit)
    return startIndex < end ? (startIndex..<end).map { SamplingRow(id: $0) } : []
}

private actor SamplingCalls {
    private(set) var count = 0

    func add() {
        count += 1
    }
}

/// SplitMix64, so a seed always gives the same draws.
struct SamplingGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
