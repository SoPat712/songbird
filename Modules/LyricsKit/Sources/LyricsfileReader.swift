import Foundation

extension LyricsParser {
    /// Reads the word times of a Lyricsfile (https://github.com/tranxuanthang/lyricsfile), the format LRCLIB keeps them in.
    ///
    /// Anyone can publish these files, so this is no YAML reader: it knows the one shape they have (or the same thing as
    /// JSON, which some are) and gives up on everything else. Nil means "use the line times instead".
    /// - Parameter length: The song's length in seconds; a file with words after its end belongs to another edit.
    public static func lyricsfile(_ text: String, length: TimeInterval, sourceName: String? = nil) -> Lyrics? {
        guard text.utf8.count <= LyricsfileReader.maximumBytes, let file = LyricsfileReader.lines(of: text),
            let lines = LyricsfileReader.checked(file, length: length)
        else { return nil }
        return rich(lines: lines, timing: .word, sourceName: sourceName)
    }
}

enum LyricsfileReader {
    static let maximumBytes = 512 * 1024
    private static let maximumLines = 1_500
    private static let maximumWordsPerLine = 300
    private static let maximumTextLength = 1_000
    /// How far past the song's end a line may start: lengths are rounded, and a record may be of a slightly longer copy.
    private static let slack = 5.0

    struct Word: Decodable, Equatable {
        var text: String
        var start: Int
        var end: Int?

        enum CodingKeys: String, CodingKey {
            case text
            case start = "start_ms"
            case end = "end_ms"
        }
    }

    struct Line: Decodable, Equatable {
        var text: String
        var start: Int
        var end: Int?
        var words: [Word]?

        enum CodingKeys: String, CodingKey {
            case text, words
            case start = "start_ms"
            case end = "end_ms"
        }
    }

    static func lines(of text: String) -> [Line]? {
        text.first { !$0.isWhitespace } == "{" ? jsonLines(text) : yamlLines(text)
    }

    // MARK: What the times and words must be like

    /// The lines as the parser takes them, or nil when a time or a word is not what the format promises.
    static func checked(_ lines: [Line], length: TimeInterval) -> [LyricsParser.RichLine]? {
        guard length > 0, lines.count <= maximumLines else { return nil }
        let end = Int((length + slack) * 1_000)
        var result: [LyricsParser.RichLine] = []
        for line in lines {
            guard isUsable(line.text), isUsable(line.start, line.end) else { return nil }
            let text = line.text.trimmingCharacters(in: .whitespaces)
            // An empty line only ends the one before it, and the last one can lie past the song.
            if line.start > end {
                guard text.isEmpty else { return nil }
                continue
            }
            guard let words = checked(line.words ?? [], in: text, before: end) else { return nil }
            // A word can begin a moment before its line says it does.
            let start = min(line.start, words.first.map { Int($0.startMs) } ?? line.start)
            result.append(
                LyricsParser.RichLine(
                    startMs: Int64(start), endMs: line.end.map(Int64.init), text: text, words: words))
        }
        return result.contains { !$0.words.isEmpty } ? result : nil
    }

    private static func checked(_ words: [Word], in text: String, before end: Int) -> [LyricsParser.RichWord]? {
        guard words.count <= maximumWordsPerLine else { return nil }
        guard words.allSatisfy({ isUsable($0.text) && isUsable($0.start, $0.end) && $0.start <= end }),
            zip(words, words.dropFirst()).allSatisfy({ $0.start <= $1.start }),
            let texts = split(text, into: words.map(\.text))
        else { return nil }
        return zip(words, texts).compactMap { word, text in
            guard !text.allSatisfy(\.isWhitespace) else { return nil }
            return LyricsParser.RichWord(startMs: Int64(word.start), endMs: word.end.map(Int64.init), text: text)
        }
    }

    /// The line's own text cut where its words begin, so spaces come from the line and syllables ("Dites-" "moi ") stay
    /// together, whether or not the file put the spaces into its words. Nil when the words aren't the line's.
    static func split(_ text: String, into words: [String]) -> [String]? {
        guard !words.isEmpty else { return [] }
        var parts: [String] = []
        var rest = text[...]
        for word in words {
            var part = ""
            for character in word where !character.isWhitespace {
                while let space = rest.first, space.isWhitespace {
                    part.append(space)
                    rest.removeFirst()
                }
                guard rest.first == character else { return nil }
                part.append(character)
                rest.removeFirst()
            }
            while let space = rest.first, space.isWhitespace {
                part.append(space)
                rest.removeFirst()
            }
            parts.append(part)
        }
        return rest.isEmpty ? parts : nil
    }

    private static func isUsable(_ text: String) -> Bool {
        text.count <= maximumTextLength && !text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private static func isUsable(_ start: Int, _ end: Int?) -> Bool {
        start >= 0 && end.map { $0 >= start } ?? true
    }

    // MARK: JSON

    private struct Metadata: Decodable {
        var offset: Int?

        enum CodingKeys: String, CodingKey { case offset = "offset_ms" }
    }

    private struct File: Decodable {
        var version: String
        var metadata: Metadata?
        var lines: [Line]?
    }

    private static func jsonLines(_ text: String) -> [Line]? {
        guard let file = try? JSONDecoder().decode(File.self, from: Data(text.utf8)), file.version == "1.0",
            // Nobody has settled yet whether an offset is added or taken away.
            file.metadata?.offset ?? 0 == 0
        else { return nil }
        return file.lines
    }

    // MARK: The YAML shape

    /// One `key: value` of the file, or the first one of a list entry (`- key: value`).
    private struct Row {
        /// The column its key starts in.
        let column: Int
        let isEntry: Bool
        let key: Substring
        /// Nil for a key with nothing after it, which a list follows.
        let value: Substring?

        init?(_ line: Substring) {
            let spaces = line.prefix { $0 == " " }.count
            var rest = line.dropFirst(spaces)
            isEntry = rest.hasPrefix("- ")
            if isEntry { rest = rest.dropFirst(2) }
            column = spaces + (isEntry ? 2 : 0)
            key = rest.prefix { ("a"..."z").contains($0) || $0 == "_" }
            rest = rest.dropFirst(key.count)
            guard !key.isEmpty, rest.first == ":" else { return nil }
            rest = rest.dropFirst()
            guard rest.isEmpty || rest.first == " " else { return nil }
            while rest.first == " " { rest.removeFirst() }
            while rest.last == " " { rest.removeLast() }
            value = rest.isEmpty ? nil : rest
        }
    }

    private static func yamlLines(_ text: String) -> [Line]? {
        var sections: Set<Substring> = []
        var section: Substring = ""
        var lines = LineList()
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if let first = raw.first, first != " ", first != "-" {
                guard let row = Row(raw), sections.insert(row.key).inserted else { return nil }
                section = row.key
                if section == "version", row.value.flatMap(scalar) != "1.0" { return nil }
                if section == "lines", let value = row.value, value != "[]" { return nil }
                continue
            }
            switch section {
            case "lines":
                if raw.allSatisfy({ $0 == " " }) { continue }
                guard let row = Row(raw), lines.take(row) else { return nil }
            case "metadata":
                // Only the offset changes anything; titles may be written in ways this doesn't read.
                if let row = Row(raw), row.key == "offset_ms", row.value != "0" { return nil }
            default:
                // The plain words, which the record has on its own.
                continue
            }
        }
        return sections.contains("version") ? lines.finished() : nil
    }

    /// Builds the lines from the rows of the file's `lines` section.
    private struct LineList {
        private var lines: [Line] = []
        private var fields = Fields()
        /// Whether `fields` belong to a line that is still being read.
        private var hasLine = false
        private var words: [Word]?
        private var word: Fields?
        private var lineColumn: Int?
        private var wordColumn: Int?

        /// The fields read so far of a line or a word.
        private struct Fields {
            var text: String?
            var start: Int?
            var end: Int?
            private var keys: Set<Substring> = []

            mutating func take(_ row: Row) -> Bool {
                guard keys.insert(row.key).inserted, let value = row.value, let text = scalar(value) else {
                    return false
                }
                switch row.key {
                case "text": self.text = text
                case "start_ms":
                    start = milliseconds(value)
                    return start != nil
                case "end_ms":
                    end = milliseconds(value)
                    return end != nil
                // The format is a draft: a new key with a plain value doesn't change what the known ones mean.
                default: break
                }
                return true
            }

            private func milliseconds(_ value: Substring) -> Int? {
                value.count <= 9 && value.allSatisfy { ("0"..."9").contains($0) } ? Int(value) : nil
            }
        }

        mutating func take(_ row: Row) -> Bool {
            if row.isEntry {
                if lineColumn == nil || row.column == lineColumn {
                    guard lines.count < maximumLines, endLine() else { return false }
                    lineColumn = row.column
                    return takeLineField(row)
                }
                guard words != nil, wordColumn == nil || row.column == wordColumn, row.column > lineColumn ?? 0,
                    endWord()
                else { return false }
                wordColumn = row.column
                var first = Fields()
                guard first.take(row) else { return false }
                word = first
                return true
            }
            if word != nil, row.column == wordColumn { return word?.take(row) == true }
            guard row.column == lineColumn else { return false }
            return endWord() && takeLineField(row)
        }

        mutating func finished() -> [Line]? { endLine() ? lines : nil }

        private mutating func takeLineField(_ row: Row) -> Bool {
            hasLine = true
            guard row.key == "words" else { return fields.take(row) }
            guard words == nil, row.value == nil || row.value == "[]" else { return false }
            words = []
            wordColumn = nil
            return true
        }

        private mutating func endWord() -> Bool {
            guard let fields = word else { return true }
            guard let text = fields.text, let start = fields.start, words?.count ?? 0 < maximumWordsPerLine else {
                return false
            }
            words?.append(Word(text: text, start: start, end: fields.end))
            word = nil
            return true
        }

        private mutating func endLine() -> Bool {
            guard endWord() else { return false }
            guard hasLine else { return true }
            guard let text = fields.text, let start = fields.start else { return false }
            lines.append(Line(text: text, start: start, end: fields.end, words: words))
            fields = Fields()
            words = nil
            hasLine = false
            return true
        }
    }

    // MARK: Values

    /// A value on one line: 'quoted', "quoted" or bare. Nil for everything else YAML allows there: anchors, aliases,
    /// tags, blocks, lists, comments, and values that go on in the next line.
    static func scalar(_ value: Substring) -> String? {
        switch value.first {
        case "'": singleQuoted(value)
        case "\"": doubleQuoted(value)
        default: bare(value)
        }
    }

    private static func bare(_ value: Substring) -> String? {
        guard let first = value.first, !"&*!|>%@`{}[],#\"'".contains(first), value != "~", value != "null",
            !value.contains(": "), !value.hasSuffix(":"), !value.contains(" #")
        else { return nil }
        // "- " would begin a list and "? " a key; "-la" and "?!" are words.
        if value == "-" || value == "?" || value.hasPrefix("- ") || value.hasPrefix("? ") { return nil }
        return String(value)
    }

    private static func singleQuoted(_ value: Substring) -> String? {
        guard value.count >= 2, value.last == "'" else { return nil }
        var text = ""
        var rest = value.dropFirst().dropLast()
        while let character = rest.popFirst() {
            // A quote inside is written twice.
            if character == "'", rest.popFirst() != "'" { return nil }
            text.append(character)
        }
        return text
    }

    private static func doubleQuoted(_ value: Substring) -> String? {
        guard value.count >= 2, value.last == "\"" else { return nil }
        var text = String.UnicodeScalarView()
        var rest = value.dropFirst().dropLast().unicodeScalars
        while let scalar = rest.popFirst() {
            if scalar == "\"" { return nil }
            guard scalar == "\\" else {
                text.append(scalar)
                continue
            }
            guard let escape = rest.popFirst() else { return nil }
            switch escape {
            case "\"", "\\", "/", " ": text.append(escape)
            case "t": text.append(" ")
            case "_": text.append("\u{A0}")
            case "x":
                guard let code = hexadecimal(&rest, digits: 2), let scalar = Unicode.Scalar(code) else { return nil }
                text.append(scalar)
            case "u":
                guard let scalar = unicodeEscape(&rest) else { return nil }
                text.append(scalar)
            case "U":
                guard let code = hexadecimal(&rest, digits: 8), let scalar = Unicode.Scalar(code) else { return nil }
                text.append(scalar)
            // A line break or a bell in the middle of a line of lyrics is not one of theirs.
            default: return nil
            }
        }
        return String(text)
    }

    /// Four digits, or two times four for a character written as a surrogate pair, as JSON writers do.
    private static func unicodeEscape(_ rest: inout Substring.UnicodeScalarView) -> Unicode.Scalar? {
        guard let code = hexadecimal(&rest, digits: 4) else { return nil }
        guard (0xD800..<0xDC00).contains(code) else { return Unicode.Scalar(code) }
        guard rest.popFirst() == "\\", rest.popFirst() == "u", let low = hexadecimal(&rest, digits: 4),
            (0xDC00..<0xE000).contains(low)
        else { return nil }
        return Unicode.Scalar(0x10000 + (code - 0xD800) << 10 + (low - 0xDC00))
    }

    private static func hexadecimal(_ rest: inout Substring.UnicodeScalarView, digits: Int) -> UInt32? {
        let code = rest.prefix(digits)
        guard code.count == digits, code.allSatisfy(\.properties.isASCIIHexDigit) else { return nil }
        rest.removeFirst(digits)
        return UInt32(String(code), radix: 16)
    }
}
