import Foundation

/// A server response can describe a different lyrics version, so both position and source text must agree.
enum LyricsTranslationMapping {
    static func translations(
        from lines: [(index: Int, source: String, text: String?)], over sourceLines: [String]
    ) -> [Int: String] {
        let sources = sourceLines.map(normalized)
        var translations: [Int: String] = [:]
        for line in lines {
            guard sources.indices.contains(line.index), sources[line.index] == normalized(line.source),
                let text = line.text
            else { continue }
            translations[line.index] = text
        }
        return translations
    }

    private static func normalized(_ text: String) -> String {
        let folded = text.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        return String(
            String.UnicodeScalarView(
                folded.unicodeScalars.filter {
                    !CharacterSet.whitespacesAndNewlines.contains($0)
                }))
    }
}
