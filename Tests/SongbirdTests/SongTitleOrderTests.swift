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

    @Test(arguments: SongTitleOrder.allCases, [150, 10_000])
    func everyLetterIsFoundInFewLooks(order: SongTitleOrder, count: Int) {
        let titles = Self.library(of: count, by: order)
        for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init) {
            let limit = order == .bytes ? letter : letter.lowercased()
            let place = titles.firstIndex { !order.key($0).utf8.lexicographicallyPrecedes(limit.utf8) } ?? count
            var positions = SongTitlePositions(total: count)
            var requests = 0
            var rounds = 0
            var found: Int?
            while found == nil, rounds < 12 {
                switch positions.nextStep(to: letter) {
                case .found(let place): found = place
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
            #expect(found == place, "\(order) \(letter)")
            #expect(requests <= (count > 200 ? 18 : 1), "\(order) \(letter): \(requests)")
            #expect(rounds <= (count > 200 ? 3 : 1), "\(order) \(letter): \(rounds)")
        }
    }

    @Test func anEmptyListAsksNothing() {
        #expect(SongTitlePositions(total: 0).nextStep(to: "M") == .found(0))
    }
}
