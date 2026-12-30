import Foundation

/// Where the words someone searched for stand in a lyric line and its neighbours. A phrase can begin on one line and end
/// on the next, and the server names only the part on the line it found.
struct LyricPhrase: Equatable {
    var before: [NSRange] = []
    var line: [NSRange] = []
    var after: [NSRange] = []

    /// Nil unless the whole phrase stands together and goes over the line's beginning or end.
    init?(_ query: String, before: String?, line: String, after: String?) {
        let wanted = Self.words(in: query).map(\.text)
        let parts = [Self.words(in: before ?? ""), Self.words(in: line), Self.words(in: after ?? "")]
        let sung = parts.enumerated().flatMap { part, words in words.map { (part: part, word: $0) } }
        guard wanted.count > 1, sung.count >= wanted.count else { return nil }
        let runs = (0...(sung.count - wanted.count)).map { sung[$0..<($0 + wanted.count)] }
        guard
            let run = runs.first(where: { run in
                zip(run, wanted).allSatisfy { $0.word.text == $1 } && run.contains { $0.part == 1 }
                    && run.contains { $0.part != 1 }
            })
        else { return nil }
        // One range for each line's part, so the spaces between its words are set the same way.
        func range(_ part: Int) -> [NSRange] {
            let words = run.filter { $0.part == part }.map(\.word.range)
            guard let first = words.first, let last = words.last else { return [] }
            return [NSRange(location: first.location, length: NSMaxRange(last) - first.location)]
        }
        self.before = range(0)
        self.line = range(1)
        self.after = range(2)
    }

    private struct Word {
        let text: String
        let range: NSRange
    }

    /// "Uh-huh" is as often typed as two words, and a dash can stand between two words without a space.
    private static let joiners: Set<Character> = ["-", "\u{2010}", "\u{2011}", "\u{2013}", "\u{2014}", "/"]

    /// The words without case, accents and punctuation: "Don’t" is typed as "dont" as often as with its apostrophe.
    private static func words(in text: String) -> [Word] {
        text.split { $0.isWhitespace || joiners.contains($0) }.compactMap { piece in
            guard let first = piece.firstIndex(where: { $0.isLetter || $0.isNumber }),
                let last = piece.lastIndex(where: { $0.isLetter || $0.isNumber })
            else { return nil }
            let word = piece[first...last]
            let plain = word.filter { $0.isLetter || $0.isNumber }
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            return Word(text: plain, range: NSRange(word.startIndex..<word.endIndex, in: text))
        }
    }
}
