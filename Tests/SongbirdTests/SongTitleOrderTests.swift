import Testing

@testable import ServerKit

struct SongTitleOrderTests {
    private static let titles = [
        "99 Problems", "About You", "adore you", "Bad Idea", "bad guy", "(Just One) Touch", "Kite", "’Til Dawn", "Zoom",
        "Éclair", "夜に駆ける",
    ]

    private static func sorted(_ titles: [String], by order: SongTitleOrder) -> [String] {
        titles.sorted { order.key($0).utf8.lexicographicallyPrecedes(order.key($1).utf8) }
    }

    @Test(arguments: SongTitleOrder.allCases)
    func theOrderIsToldFromSortedTitles(order: SongTitleOrder) {
        #expect(SongTitleOrder.of([Self.sorted(Self.titles, by: order)]) == order)
    }

    @Test func eachServersOrder() {
        #expect(
            Self.sorted(Self.titles, by: .words) == [
                "99 Problems", "About You", "adore you", "bad guy", "Bad Idea", "Éclair", "(Just One) Touch", "Kite",
                "’Til Dawn", "Zoom", "夜に駆ける",
            ])
        #expect(Self.sorted(Self.titles, by: .folded).first == "(Just One) Touch")
        #expect(
            Self.sorted(Self.titles, by: .bytes).prefix(5) == [
                "(Just One) Touch", "99 Problems", "About You", "Bad Idea", "Kite",
            ])
    }

    /// Titles with odd ones out in every order: some begin with a bracket, a digit, a small letter or an accent.
    private static func library(of count: Int, by order: SongTitleOrder) -> [String] {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let titles = (0..<count).map { index in
            let word = "\(letters[index * index % 26])\(letters[index * 7 % 26].lowercased()) song \(index)"
            return switch index % 40 {
            case 0: "(\(word))"
            case 1: "\(index % 100) \(word)"
            case 2...5: word.lowercased()
            case 6: "É\(word)"
            default: word
            }
        }
        return sorted(titles, by: order)
    }

    private static let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)

    private static func place(of letter: String, in titles: [String], by order: SongTitleOrder) -> Int {
        let limit = order == .bytes ? letter : letter.lowercased()
        return titles.firstIndex { !order.key($0).utf8.lexicographicallyPrecedes(limit.utf8) } ?? titles.count
    }

    /// The search as the library runs it, starting from the titles at `known`.
    private static func search(
        for letter: String, in titles: [String], knowing known: [Int] = []
    ) -> (found: Int?, requests: Int, rounds: Int) {
        var positions = SongTitlePositions(
            total: titles.count, titles: Dictionary(uniqueKeysWithValues: known.map { ($0, titles[$0]) }))
        var requests = 0
        var rounds = 0
        while rounds < 12 {
            switch positions.nextStep(to: letter) {
            case .found(let place): return (place, requests, rounds)
            case .look(let places):
                requests += places.count
                rounds += 1
                positions.note(Dictionary(uniqueKeysWithValues: places.map { ($0, titles[$0]) }))
            case .read(let range):
                #expect(range.count <= SongTitlePositions.readAtOnce)
                requests += 1
                rounds += 1
                positions.note(Dictionary(uniqueKeysWithValues: range.map { ($0, titles[$0]) }))
            }
        }
        return (nil, requests, rounds)
    }

    @Test(arguments: SongTitleOrder.allCases, [150, 10_000])
    func everyLetterIsFoundInFewLooks(order: SongTitleOrder, count: Int) {
        let titles = Self.library(of: count, by: order)
        for letter in Self.letters {
            let (found, requests, rounds) = Self.search(for: letter, in: titles)
            #expect(found == Self.place(of: letter, in: titles, by: order), "\(order) \(letter)")
            #expect(requests <= (count > 200 ? 18 : 1), "\(order) \(letter): \(requests)")
            #expect(rounds <= (count > 200 ? 3 : 1), "\(order) \(letter): \(rounds)")
        }
    }

    /// The search begins with the list's first title, or with the ends of the page on screen. On older servers a title
    /// in quotes comes first, which newer ones file under its letter.
    @Test(
        arguments: SongTitleOrder.allCases, ["'Til Dawn", "\"Heroes\"", "(Everything I Do)", "'Bout You", "#1 Crush"])
    func aFirstTitleInQuotesMisleadsNoLetter(order: SongTitleOrder, first: String) {
        let plain = (0..<1_000).map { "\(Self.letters[$0 % 26])\(Self.letters[$0 / 26 % 26].lowercased()) song \($0)" }
        let titles = Self.sorted(plain + [first], by: order)
        for known in [[0], [0, 199]] {
            for letter in Self.letters {
                let (found, _, rounds) = Self.search(for: letter, in: titles, knowing: known)
                #expect(found == Self.place(of: letter, in: titles, by: order), "\(order) \(first) \(letter) \(known)")
                #expect(rounds <= 4, "\(order) \(first) \(letter): \(rounds)")
            }
        }
    }

    @Test func aTitlePastTheCountIsLeftOut() {
        var positions = SongTitlePositions(total: 300, titles: [0: "Abel", 300: "Abel"])
        positions.note([299: "About", 512: "About"])
        #expect(positions.titles.keys.sorted() == [0, 299])
        #expect(positions.nextStep(to: "Z") == .found(300))
    }

    @Test func anEmptyListAsksNothing() {
        #expect(SongTitlePositions(total: 0).nextStep(to: "M") == .found(0))
    }
}
