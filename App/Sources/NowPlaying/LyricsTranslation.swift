import CryptoKit
import Foundation
import NaturalLanguage

/// Language detection runs once when preparing a song, away from the lyric drawing path.
enum LyricsTranslationDetection {
    static func targetLanguage(
        preferredLanguages: [String] = Locale.preferredLanguages,
        fallback: Locale.Language = Locale.current.language
    ) -> String {
        preferredLanguages.first.map { Locale.Language(identifier: $0).minimalIdentifier } ?? fallback.minimalIdentifier
    }

    static func needsTranslation(_ text: String, targetLanguage: String) -> Bool {
        translationLine(text, index: 0, targetLanguage: Locale.Language(identifier: targetLanguage)) != nil
    }

    static func plan(for lines: [String], targetLanguage: String) -> LyricsTranslationPlan {
        let target = Locale.Language(identifier: targetLanguage)
        var seen: Set<String> = []
        let distinct = lines.enumerated().filter { _, text in
            text.contains(where: \.isLetter) && seen.insert(text).inserted
        }
        let songLanguages = languageHypotheses(for: distinct.map(\.element).joined(separator: "\n"))
        if let song = songLanguages.first, song.language != .undetermined, song.probability >= 0.6,
            Locale.Language(identifier: song.language.rawValue).languageCode != target.languageCode
        {
            let translatable = distinct.compactMap { index, text -> LyricsTranslationPlan.Line? in
                if !foreignLetters(in: text, targetLanguage: target).isEmpty {
                    return translationLine(text, index: index, targetLanguage: target)
                }
                if isLongEnoughToJudge(text), let line = languageHypotheses(for: text).first,
                    line.probability >= 0.8,
                    Locale.Language(identifier: line.language.rawValue).languageCode == target.languageCode
                {
                    return nil
                }
                return .init(index: index, text: text, sourceLanguage: song.language.rawValue)
            }
            return LyricsTranslationPlan(targetLanguage: target.minimalIdentifier, lines: translatable)
        }
        var otherScriptLines = 0
        let translatable = distinct.compactMap { index, text -> LyricsTranslationPlan.Line? in
            guard let line = translationLine(text, index: index, targetLanguage: target) else { return nil }
            if !foreignLetters(in: text, targetLanguage: target).isEmpty { otherScriptLines += 1 }
            return line
        }
        // A line in another script always counts. In the listener's own script, a song needs a real share of
        // other-language lines, so one stray "Oh là là" in an English song shows no translate button.
        let sameScriptLines = translatable.count - otherScriptLines
        let isWorthTranslating =
            otherScriptLines > 0
            || sameScriptLines >= max(2, Int((Double(distinct.count) * 0.1).rounded(.up)))
        guard isWorthTranslating else {
            return LyricsTranslationPlan(targetLanguage: target.minimalIdentifier, lines: [])
        }
        return LyricsTranslationPlan(
            targetLanguage: target.minimalIdentifier,
            lines: expanding(translatable, over: distinct, targetLanguage: target)
        )
    }

    /// In a song that mixes languages, a line judged alone is often too short ("Un, dos, tres") or one the recognizer
    /// can't place (romanized Hindi), so only about a third of the foreign lines were found. Each line is
    /// judged again with the whole song's words: it is foreign when it has any word of the song's foreign lines that
    /// its confidently native lines never use. Sending a line too many is cheap, since a translation that comes back
    /// unchanged is dropped, while a missed line ("O mere pin code ka number") shows no translation at all. A line in the listener's script then translates from the song's main
    /// foreign language unless its own guess is confident, since a one-line guess is often a neighbor ("ca", "fi").
    private static func expanding(
        _ seeds: [LyricsTranslationPlan.Line], over distinct: [(offset: Int, element: String)],
        targetLanguage target: Locale.Language
    ) -> [LyricsTranslationPlan.Line] {
        let sameScriptSeeds = seeds.filter { foreignLetters(in: $0.text, targetLanguage: target).isEmpty }
        let seedLanguages = sameScriptSeeds.compactMap(\.sourceLanguage)
        let languageCounts = seedLanguages.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        guard let mainLanguage = seedLanguages.first(where: { languageCounts[$0] == languageCounts.values.max() })
        else {
            return seeds
        }

        let seedsByIndex = Dictionary(uniqueKeysWithValues: seeds.map { ($0.index, $0) })
        let candidates = distinct.filter { seedsByIndex[$0.offset] == nil && $0.element.contains(where: \.isLetter) }
        let hypotheses = Dictionary(
            uniqueKeysWithValues: candidates.map { ($0.offset, languageHypotheses(for: $0.element)) })
        let nativeLines = Set(
            candidates.filter { line in
                guard isLongEnoughToJudge(line.element), let top = hypotheses[line.offset]?.first else { return false }
                return Locale.Language(identifier: top.language.rawValue).languageCode == target.languageCode
                    && top.probability >= 0.6
            }.map(\.offset))
        let nativeWords = candidates.filter { nativeLines.contains($0.offset) }.reduce(into: Set<String>()) {
            $0.formUnion(words(in: $1.element))
        }

        var foreign = Set(sameScriptSeeds.map(\.index))
        var foreignWords = sameScriptSeeds.reduce(into: Set<String>()) { $0.formUnion(words(in: $1.text)) }
            .subtracting(nativeWords)
        // Newly found lines lend their words to the next pass ("O tere kaandhe ka jo til hai" brings "ka").
        for _ in 0..<3 {
            let found = candidates.filter { line in
                guard !foreign.contains(line.offset), !nativeLines.contains(line.offset) else { return false }
                let lineWords = words(in: line.element)
                let foreignCount = lineWords.intersection(foreignWords).count
                if foreignCount > 0 { return true }
                if target.languageCode == .english, hasMarksForeignToEnglish(line.element) { return true }
                guard isLongEnoughToJudge(line.element), let ranked = hypotheses[line.offset], let top = ranked.first
                else {
                    return false
                }
                let nativeProbability =
                    ranked.first {
                        Locale.Language(identifier: $0.language.rawValue).languageCode == target.languageCode
                    }?.probability ?? 0
                return top.language.rawValue == mainLanguage && top.probability >= 0.4 && nativeProbability < 0.2
            }
            guard !found.isEmpty else { break }
            for line in found {
                foreign.insert(line.offset)
                foreignWords.formUnion(words(in: line.element).subtracting(nativeWords))
            }
        }

        return distinct.compactMap { index, text in
            if let seed = seedsByIndex[index], !foreignLetters(in: text, targetLanguage: target).isEmpty { return seed }
            guard foreign.contains(index) else { return nil }
            let own = seedsByIndex[index]?.sourceLanguage
            let ownIsConfident =
                own.map { own in
                    languageHypotheses(for: text).first.map { $0.language.rawValue == own && $0.probability >= 0.9 }
                        ?? false
                } ?? false
            return .init(index: index, text: text, sourceLanguage: ownIsConfident ? own : mainLanguage)
        }
    }

    private static func words(in text: String) -> Set<String> {
        Set(withoutLookAlikes(text).lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 2 })
    }

    /// Accented Latin letters, "¿" and "¡" never appear in plain English words.
    private static func hasMarksForeignToEnglish(_ text: String) -> Bool {
        text.contains { $0 == "¿" || $0 == "¡" }
            || text.decomposedStringWithCanonicalMapping.unicodeScalars.contains {
                (0x0300...0x036F).contains($0.value)
            }
    }

    /// Each word counts once: a line that only repeats a sound ("Na-na-na-na, na-na, yeah") is long but says nothing
    /// about its language, and an English song full of them showed the translate button for "Hungarian".
    private static func isLongEnoughToJudge(_ text: String) -> Bool {
        let distinct = Set(text.lowercased().split { !$0.isLetter && $0 != "'" && $0 != "’" })
        return distinct.count >= 2 && distinct.joined().filter(\.isLetter).count >= 10
    }

    private static func languageHypotheses(for text: String) -> [(language: NLLanguage, probability: Double)] {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(withoutLookAlikes(text))
        return recognizer.languageHypotheses(withMaximum: 3)
            .map { (language: $0.key, probability: $0.value) }
            .sorted { $0.probability > $1.probability }
    }

    private static func foreignLetters(in text: String, targetLanguage: Locale.Language) -> [Unicode.Scalar] {
        let targetScript = Locale.Language(identifier: targetLanguage.maximalIdentifier).script?.identifier
        return withoutLookAlikes(text).unicodeScalars.filter { scalar in
            guard CharacterSet.letters.contains(scalar), let script = script(of: scalar) else { return false }
            return !uses(script, targetScript: targetScript)
        }
    }

    private static func translationLine(
        _ text: String, index: Int, targetLanguage: Locale.Language
    ) -> LyricsTranslationPlan.Line? {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return nil }
        let foreignLetters = foreignLetters(in: text, targetLanguage: targetLanguage)
        // In the listener's own script, a couple of words aren't enough to tell a language from a name or a
        // sound ("Oh là là", "Ay ay"); only longer lines are judged.
        if foreignLetters.isEmpty {
            guard isLongEnoughToJudge(text) else { return nil }
        }
        let recognizer = NLLanguageRecognizer()
        // A short Hangul phrase must not disappear behind a longer English phrase's language score.
        let sample = foreignLetters.isEmpty ? withoutLookAlikes(text) : String(String.UnicodeScalarView(foreignLetters))
        recognizer.processString(sample)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
        let ranked = hypotheses.sorted { $0.value > $1.value }
        let dominant = recognizer.dominantLanguage
        let source = dominant.map { Locale.Language(identifier: $0.rawValue) }
        let hasForeignScript = !foreignLetters.isEmpty
        if !hasForeignScript {
            guard let dominant, dominant != .undetermined,
                source?.languageCode != targetLanguage.languageCode,
                (hypotheses[dominant] ?? 0) >= 0.65,
                (ranked.first?.value ?? 0) - (ranked.dropFirst().first?.value ?? 0) >= 0.2
            else { return nil }
        }
        let scriptLanguage: String? =
            foreignLetters.contains { script(of: $0) == "Hang" }
            ? "ko"
            : foreignLetters.contains { script(of: $0) == "Kana" } ? "ja" : nil
        let sourceIdentifier = scriptLanguage ?? (dominant == .undetermined ? nil : source?.minimalIdentifier)
        return LyricsTranslationPlan.Line(index: index, text: text, sourceLanguage: sourceIdentifier)
    }

    /// Lyrics sources mark their copies by swapping a few Latin letters for identical Cyrillic or Greek ones
    /// ("l\u{435}ash": an English song showed the translate button for "Bulgarian"). In a word that also
    /// has Latin letters, each look-alike reads as the Latin letter it imitates. Words written wholly in another
    /// script are untouched.
    static func withoutLookAlikes(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { lookAlikes[$0] != nil }) else { return text }
        var result = String.UnicodeScalarView()
        var word: [Unicode.Scalar] = []
        func flush() {
            let isLatinWord = word.contains { script(of: $0) == "Latn" }
            result.append(contentsOf: isLatinWord ? word.map { lookAlikes[$0] ?? $0 } : word)
            word.removeAll()
        }
        for scalar in text.unicodeScalars {
            if CharacterSet.letters.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar) {
                word.append(scalar)
            } else {
                flush()
                result.append(scalar)
            }
        }
        flush()
        return String(result)
    }

    /// Cyrillic and Greek letters drawn the same as a Latin letter.
    private static let lookAlikes: [Unicode.Scalar: Unicode.Scalar] = [
        "\u{430}": "a", "\u{435}": "e", "\u{43E}": "o", "\u{440}": "p", "\u{441}": "c", "\u{443}": "y", "\u{445}": "x",
        "\u{456}": "i", "\u{458}": "j", "\u{455}": "s", "\u{501}": "d", "\u{4CF}": "l", "\u{4BB}": "h", "\u{51B}": "q",
        "\u{51D}": "w", "\u{410}": "A", "\u{412}": "B", "\u{415}": "E", "\u{41A}": "K", "\u{41C}": "M", "\u{41D}": "H",
        "\u{41E}": "O", "\u{420}": "P", "\u{421}": "C", "\u{422}": "T", "\u{425}": "X", "\u{406}": "I", "\u{408}": "J",
        "\u{405}": "S", "\u{4AE}": "Y", "\u{391}": "A", "\u{392}": "B", "\u{395}": "E", "\u{396}": "Z", "\u{397}": "H",
        "\u{399}": "I", "\u{39A}": "K", "\u{39C}": "M", "\u{39D}": "N", "\u{39F}": "O", "\u{3A1}": "P", "\u{3A4}": "T",
        "\u{3A5}": "Y", "\u{3A7}": "X", "\u{3BF}": "o", "\u{3BD}": "v", "\u{3B9}": "i", "\u{3B1}": "a",
    ]

    private static func uses(_ script: String, targetScript: String?) -> Bool {
        switch targetScript {
        case "Kore": script == "Hang" || script == "Hani"
        case "Jpan", "Hrkt": script == "Kana" || script == "Hani"
        case "Hans", "Hant": script == "Hani"
        default: script == targetScript
        }
    }

    private static func script(of scalar: Unicode.Scalar) -> String? {
        switch scalar.value {
        case 0x0041...0x024F, 0x1E00...0x1EFF, 0xAB30...0xAB6F: "Latn"
        case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7FF: "Hang"
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D, 0x1B000...0x1B16F: "Kana"
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: "Hani"
        case 0x0400...0x052F, 0x2DE0...0x2DFF, 0xA640...0xA69F: "Cyrl"
        case 0x0370...0x03FF, 0x1F00...0x1FFF: "Grek"
        case 0x0590...0x05FF, 0xFB1D...0xFB4F: "Hebr"
        case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: "Arab"
        case 0x0900...0x097F, 0xA8E0...0xA8FF: "Deva"
        case 0x0980...0x09FF: "Beng"
        case 0x0A00...0x0A7F: "Guru"
        case 0x0A80...0x0AFF: "Gujr"
        case 0x0B80...0x0BFF: "Taml"
        case 0x0C00...0x0C7F: "Telu"
        case 0x0C80...0x0CFF: "Knda"
        case 0x0D00...0x0D7F: "Mlym"
        case 0x0E00...0x0E7F: "Thai"
        default: nil
        }
    }
}

struct LyricsTranslationPlan: Codable, Equatable, Sendable {
    struct Line: Codable, Equatable, Sendable {
        let index: Int
        let text: String
        let sourceLanguage: String?
    }

    struct Group: Equatable, Sendable {
        let sourceLanguage: String?
        var lines: [Line]
    }

    let targetLanguage: String
    let lines: [Line]

    var hasTranslatableLines: Bool { !lines.isEmpty }

    var groups: [Group] {
        var groups: [Group] = []
        for line in lines {
            if let index = groups.firstIndex(where: { $0.sourceLanguage == line.sourceLanguage }) {
                groups[index].lines.append(line)
            } else {
                groups.append(Group(sourceLanguage: line.sourceLanguage, lines: [line]))
            }
        }
        return groups
    }

    func translations(from responses: [(clientIdentifier: String?, targetText: String)]) -> [Int: String] {
        let sources = Dictionary(uniqueKeysWithValues: lines.map { ($0.index, $0.text) })
        var translations: [Int: String] = [:]
        for response in responses {
            guard let identifier = response.clientIdentifier, let index = Int(identifier), let source = sources[index],
                !response.targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !Self.isNearlyUnchanged(source, response.targetText)
            else { continue }
            translations[index] = response.targetText
        }
        return translations
    }

    /// A line sent in case it was foreign often comes back with an accent dropped or one word respelled; that is the
    /// same line, not a translation worth showing. Only a one-word swap of near-identical words counts as unchanged
    /// (same letters once case and accents are folded, or at most a quarter of the shorter word's letters differing):
    /// "amor" → "amour" is hidden, "tres" → "three" and "adiós" → "goodbye" are shown, as are short lines ("Uno" →
    /// "One") and a word added or dropped. The same rule as Allstarr's server translation.
    private static func isNearlyUnchanged(_ source: String, _ translation: String) -> Bool {
        guard normalized(source) != normalized(translation), !repeatsTheSameWords(source, translation) else {
            return true
        }
        let from = foldedWords(source)
        let to = foldedWords(translation)
        guard from.count >= 3, from.count == to.count else { return from == to }
        let changed = zip(from, to).filter { $0 != $1 }
        guard changed.count <= 1 else { return false }
        guard let (word, other) = changed.first else { return true }
        return letterDistance(word, other) * 4 <= min(word.count, other.count)
    }

    /// A translation made of the line's own words says nothing new, however often it repeats them: a line of thirteen
    /// "la"s came back from a server with fourteen, and an English song offered a translation for it.
    static func repeatsTheSameWords(_ source: String, _ translation: String) -> Bool {
        Set(foldedWords(source)) == Set(foldedWords(translation))
    }

    private static func letterDistance(_ word: String, _ other: String) -> Int {
        let from = Array(word)
        let to = Array(other)
        var previous = Array(0...to.count)
        for (i, letter) in from.enumerated() {
            var current = [i + 1]
            for (j, otherLetter) in to.enumerated() {
                current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (letter == otherLetter ? 0 : 1)))
            }
            previous = current
        }
        return previous[to.count]
    }

    private static func foldedWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // One request per distinct text still supplies every occurrence of a repeated chorus.
    func expanding(_ translations: [Int: String], over sourceLines: [String]) -> [Int: String] {
        let values = Dictionary(
            uniqueKeysWithValues: lines.compactMap { line in
                translations[line.index].map { (line.text, $0) }
            })
        return Dictionary(
            uniqueKeysWithValues: sourceLines.enumerated().compactMap { index, text in
                values[text].map { (index, $0) }
            })
    }

    /// A repeated line still needs a device request when only another occurrence has a server result.
    func excluding(_ translations: [Int: String], over sourceLines: [String]) -> Self {
        let planned = Dictionary(uniqueKeysWithValues: lines.map { ($0.text, $0) })
        var seen: Set<String> = []
        let remaining = sourceLines.enumerated().compactMap { index, text -> Line? in
            guard translations[index] == nil, let line = planned[text], seen.insert(text).inserted else { return nil }
            return Line(index: index, text: text, sourceLanguage: line.sourceLanguage)
        }
        return Self(targetLanguage: targetLanguage, lines: remaining)
    }

    private static func normalized(_ text: String) -> String {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(
            String.UnicodeScalarView(
                folded.unicodeScalars.filter {
                    !CharacterSet.punctuationCharacters.contains($0)
                        && !CharacterSet.whitespacesAndNewlines.contains($0)
                }))
    }
}

struct LyricsTranslationCacheKey: Codable, Hashable, Sendable {
    let songID: String
    let targetLanguage: String
    let accountID: UUID?
    let version: Int

    /// 3: look-alike letters no longer count as another language, so older plans are judged again.
    /// 4: a mixed song's lines are judged with the whole song's words, so older plans that missed lines are redone.
    init(songID: String, targetLanguage: String, accountID: UUID? = nil, version: Int = 6) {
        self.songID = songID
        self.targetLanguage = Locale.Language(identifier: targetLanguage).minimalIdentifier
        self.accountID = accountID
        self.version = version
    }

    var fileName: String {
        let parts = [String(version), songID, targetLanguage, accountID?.uuidString ?? ""]
        let data = Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + ".json"
    }
}

/// Serializes detection and small cache files without blocking the main actor.
actor LyricsTranslationCache {
    static let shared = LyricsTranslationCache()

    struct Preparation: Sendable {
        let plan: LyricsTranslationPlan
        let translations: [Int: String]?
        var serverTranslations: [Int: String]? = nil

        var isAvailable: Bool { plan.hasTranslatableLines && translations?.isEmpty != true }
    }

    private struct Entry: Codable, Sendable {
        let key: LyricsTranslationCacheKey
        let sourceLines: [String]
        let plan: LyricsTranslationPlan
        var translations: [Int: String]? = nil
        var serverTranslations: [Int: String]? = nil
        /// When the server's translations were read; nil in files written before this was kept.
        var serverReadAt: Date? = nil
        /// The server version that gave them; nil when it wasn't known.
        var serverVersion: String? = nil
    }

    /// How long the server's translations are shown before it is asked again. The server's translations get better
    /// (romanized lyrics: "Mann mast magan" came back untranslated), and a song translated once kept
    /// its first answer for as long as its cache file lived.
    static let serverFreshness: TimeInterval = 60 * 60

    private struct ServerRequest {
        let id = UUID()
        let sourceLines: [String]
        let task: Task<[Int: String], any Error>
    }

    private let directory: URL
    private var entries: [LyricsTranslationCacheKey: Entry] = [:]
    private var recentKeys: [LyricsTranslationCacheKey] = []
    private var serverRequests: [LyricsTranslationCacheKey: ServerRequest] = [:]

    init(directory: URL = URL.cachesDirectory.appending(path: "Songbird/Translations", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    func preparation(for key: LyricsTranslationCacheKey, lines: [String]) -> Preparation {
        let entry = cachedEntry(for: key, lines: lines)
        return Preparation(
            plan: entry.plan, translations: entry.translations, serverTranslations: entry.serverTranslations)
    }

    /// Shares an in-flight server request across view restarts; cached results need no connection.
    func serverTranslations(
        for key: LyricsTranslationCacheKey, lines: [String], serverVersion: String? = nil,
        load: (@Sendable () async throws -> [Int: String])?
    ) async throws -> [Int: String] {
        if let translations = cachedEntry(for: key, lines: lines).serverTranslations { return translations }
        guard let load else { return [:] }
        let request: ServerRequest
        if let existing = serverRequests[key], existing.sourceLines == lines {
            request = existing
        } else {
            request = ServerRequest(sourceLines: lines, task: Task { try await load() })
            serverRequests[key] = request
        }
        defer {
            // An older waiter must not clear a replacement request after a failure or a lyrics change.
            if serverRequests[key]?.id == request.id { serverRequests[key] = nil }
        }
        let translations = Self.worthShowing(try await request.task.value, over: lines)
        if serverRequests[key]?.id == request.id {
            // A full cache must not discard a successful server response.
            try? storeServerTranslations(translations, for: key, lines: lines, serverVersion: serverVersion)
        }
        return translations
    }

    /// Whether the server's saved translations for these lines should be asked for again: they are old, or the
    /// server has been updated since it gave them, which is when its translations change.
    func serverRefreshIsDue(
        for key: LyricsTranslationCacheKey, lines: [String], serverVersion: String? = nil, now: Date = .now
    ) -> Bool {
        let entry = cachedEntry(for: key, lines: lines)
        guard entry.serverTranslations != nil else { return false }
        if let serverVersion, entry.serverVersion != serverVersion { return true }
        return entry.serverReadAt.map { now.timeIntervalSince($0) >= Self.serverFreshness } ?? true
    }

    /// Asks the server again, keeps its answer and returns whether the translations changed. A failed read leaves
    /// the saved ones as they are, to be tried again the next time the song is opened.
    func refreshServerTranslations(
        for key: LyricsTranslationCacheKey, lines: [String], serverVersion: String? = nil,
        load: @Sendable () async throws -> [Int: String]
    ) async throws -> Bool {
        let previous = cachedEntry(for: key, lines: lines).serverTranslations
        let translations = try await load()
        try storeServerTranslations(translations, for: key, lines: lines, serverVersion: serverVersion)
        return cachedEntry(for: key, lines: lines).serverTranslations != previous
    }

    private func cachedEntry(for key: LyricsTranslationCacheKey, lines: [String]) -> Entry {
        if let entry = entries[key], entry.sourceLines == lines {
            remember(entry)
            return entry
        }
        let file = directory.appendingPathComponent(key.fileName)
        if let data = try? Data(contentsOf: file),
            let entry = try? JSONDecoder().decode(Entry.self, from: data), entry.key == key, entry.sourceLines == lines
        {
            remember(entry)
            return entry
        }
        let plan = LyricsTranslationDetection.plan(for: lines, targetLanguage: key.targetLanguage)
        let entry = Entry(key: key, sourceLines: lines, plan: plan)
        remember(entry)
        return entry
    }

    func store(_ translations: [Int: String], for key: LyricsTranslationCacheKey, lines: [String]) throws {
        var entry = cachedEntry(for: key, lines: lines)
        let differing = entry.plan.translations(
            from: translations.map { (clientIdentifier: String($0.key), targetText: $0.value) })
        entry.translations = entry.plan.expanding(differing, over: lines)
        try write(entry)
    }

    func storeServerTranslations(
        _ translations: [Int: String], for key: LyricsTranslationCacheKey, lines: [String], serverVersion: String? = nil
    ) throws {
        var entry = cachedEntry(for: key, lines: lines)
        entry.serverTranslations = Self.worthShowing(translations, over: lines)
        entry.serverReadAt = .now
        entry.serverVersion = serverVersion
        try write(entry)
    }

    /// The server has already chosen the lines and dropped most unchanged ones.
    private static func worthShowing(_ translations: [Int: String], over lines: [String]) -> [Int: String] {
        translations.filter {
            lines.indices.contains($0.key) && !LyricsTranslationPlan.repeatsTheSameWords(lines[$0.key], $0.value)
        }
    }

    private func write(_ entry: Entry) throws {
        remember(entry)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(
            to: directory.appendingPathComponent(entry.key.fileName), options: .atomic)
    }

    private func remember(_ entry: Entry) {
        entries[entry.key] = entry
        recentKeys.removeAll { $0 == entry.key }
        recentKeys.append(entry.key)
        if recentKeys.count > 24 {
            let oldest = recentKeys.removeFirst()
            entries.removeValue(forKey: oldest)
            serverRequests.removeValue(forKey: oldest)
        }
    }
}
