import Foundation

/// Puts back the spaces between timed words that a server left out. Jellyfin trims every word of a lyrics file with word
/// times, so each line arrives as one long word ("webringittoo").
enum LyricsWordSpacing {
    /// The words of each line, with a space after those that need one. Nil when the song has spaces somewhere, and so
    /// lost none, or when nothing says that its pieces are whole words.
    static func restored(_ lines: [[String]]) -> [[String]]? {
        let timed = lines.filter { $0.count > 1 }
        guard timed.count >= 3, !timed.contains(where: { $0.contains { $0.contains(where: \.isWhitespace) } }) else {
            return nil
        }
        // Timed by the syllable or the letter: where its words end can't be told.
        let pieces = timed.joined().filter { $0.contains { $0.isLetter && !isWrittenWithoutSpaces($0) } }
        guard !pieces.isEmpty, pieces.reduce(0, { $0 + $1.count }) >= pieces.count * 2 else { return nil }
        return lines.map { words in
            words.enumerated().map { index, word in
                index + 1 < words.count && needsSpace(after: word, before: words[index + 1]) ? word + " " : word
            }
        }
    }

    /// `text` with each of its `words` replaced by the one in `spaced`; nil when they aren't all in it, in order.
    static func text(_ text: String, words: [String], spaced: [String]) -> String? {
        var result = ""
        var rest = text[...]
        for (word, spaced) in zip(words, spaced) {
            guard let range = rest.range(of: word) else { return nil }
            result += rest[..<range.lowerBound] + spaced
            rest = rest[range.upperBound...]
        }
        return result + rest
    }

    private static func needsSpace(after word: String, before next: String) -> Bool {
        guard let last = word.last, let first = next.first,
            !isWrittenWithoutSpaces(last), !isWrittenWithoutSpaces(first)
        else { return false }
        // "ha-" + "ha", "(" + "you", "know" + ")", "that" + "'s", "l'" + "amour".
        if "-‐‑([{¿¡“".contains(last) || ")]},.!?;:…”".contains(first) { return false }
        // "M." + "A." + "F.": letters of one name.
        if isInitial(word), isInitial(next) { return false }
        let (beginning, ending) = (plain(word), plain(next))
        return !["l'", "d'", "j'", "c'", "s'", "n'", "m'", "t'", "qu'"].contains(beginning)
            && !["'s", "'t", "'re", "'ve", "'ll", "'d", "'m"].contains(ending)
    }

    private static func isInitial(_ word: String) -> Bool {
        word.count == 2 && word.last == "." && word.first?.isLetter == true
    }

    private static func plain(_ word: String) -> String { word.lowercased().replacing("’", with: "'") }

    /// Chinese, Japanese, Thai, Lao, Burmese and Khmer, and the punctuation of the first two.
    private static func isWrittenWithoutSpaces(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        return switch scalar {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x2E80...0x312F, 0x31A0...0x31FF, 0x3400...0x4DBF,
            0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF:
            true
        default: false
        }
    }
}
