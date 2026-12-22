import Foundation
import Testing

struct LyricsTranslationTests {
    private static let spanishSong = [
        "La luz de la mañana entra despacio por la ventana",
        "Las estrellas nos esperan al final del camino",
        "Ay, mi amor",
        "Te quiero",
        "Cuando despierto sigo recordando tu sonrisa",
        "Tus palabras se quedaron escondidas en mi pecho",
        "Caminamos por las calles sin saber adónde vamos",
        "Esta noche quiero verte y escuchar tu voz de nuevo",
        "Aunque pasen muchos años nunca olvidaré tus ojos",
        "Nuestro corazón encuentra la esperanza cada día",
    ]

    @Test(arguments: [
        "We left our shadows by the river",
        "We'll meet where the lanterns end",
        "The morning light is coming through the window",
    ])
    func englishLinesNeedNoTranslation(text: String) {
        #expect(!LyricsTranslationDetection.needsTranslation(text, targetLanguage: "en-US"))
    }

    @Test(arguments: ["평온한 오후", "별빛이 우리를 기다려", "작은 창문 너머로 내일을 불러"])
    func koreanLinesNeedTranslationForEnglish(text: String) {
        #expect(LyricsTranslationDetection.needsTranslation(text, targetLanguage: "en"))
    }

    @Test(arguments: [
        "평온한 Afternoon",
        "We spend the afternoon beside the river, 평온한",
        "We'll meet again tonight 별빛",
    ])
    func mixedLinesNeedTranslationEvenWhenEnglishDominates(text: String) {
        #expect(LyricsTranslationDetection.needsTranslation(text, targetLanguage: "en-GB"))
    }

    @Test(arguments: [
        "La lumière du matin traverse doucement la fenêtre",
        "La luz de la mañana entra despacio por la ventana",
    ])
    func confidentForeignLanguageNeedsTranslationWithSharedScript(text: String) {
        #expect(LyricsTranslationDetection.needsTranslation(text, targetLanguage: "en"))
    }

    @Test(arguments: ["", "   ", "123 456", "1,234.56", "… !? — (♪)", "１２３４", "١٢٣"])
    func numbersAndPunctuationNeedNoTranslation(text: String) {
        #expect(!LyricsTranslationDetection.needsTranslation(text, targetLanguage: "en"))
    }

    @Test(arguments: ["평온한 오후", "별빛이 우리를 기다려", "작은 창문 너머로 내일을 불러"])
    func koreanLinesNeedNoTranslationForKorean(text: String) {
        #expect(!LyricsTranslationDetection.needsTranslation(text, targetLanguage: "ko-KR"))
    }

    @Test func preferredLanguageWinsAndEmptyPreferencesUseFallback() {
        let fallback = Locale.Language(identifier: "ko-KR")
        let preferred = LyricsTranslationDetection.targetLanguage(
            preferredLanguages: ["en-GB", "ko"], fallback: fallback)
        let withoutPreferences = LyricsTranslationDetection.targetLanguage(preferredLanguages: [], fallback: fallback)

        #expect(preferred == Locale.Language(identifier: "en-GB").minimalIdentifier)
        #expect(withoutPreferences == fallback.minimalIdentifier)
    }

    @Test func planKeepsOriginalIndicesAndDetectsMixedLinesAsKorean() {
        let plan = LyricsTranslationDetection.plan(
            for: ["We left our shadows by the river", "평온한 Afternoon", "123", "(별빛이 우리를 기다려)"],
            targetLanguage: "en"
        )

        #expect(plan.hasTranslatableLines)
        #expect(plan.lines.map(\.index) == [1, 3])
        #expect(plan.lines.map(\.text) == ["평온한 Afternoon", "(별빛이 우리를 기다려)"])
        #expect(plan.lines.allSatisfy { $0.sourceLanguage == "ko" })
    }

    @Test func englishSongHasNoTranslatableLines() {
        let plan = LyricsTranslationDetection.plan(
            for: ["We left our shadows by the river", "We'll meet where the lanterns end", "123"], targetLanguage: "en"
        )

        #expect(!plan.hasTranslatableLines)
        #expect(plan.groups.isEmpty)
    }

    @Test(arguments: ["Oh là là", "Ay ay", "Olé", "Mamacita"])
    func shortLinesInTheListenersScriptAreNotJudged(text: String) {
        #expect(!LyricsTranslationDetection.needsTranslation(text, targetLanguage: "en"))
    }

    @Test(arguments: ["Na-na-na-na-na, na-na-na-na, yeah", "(La la la la la la la la)", "Rah, rah-ah-ah-ah"])
    func aRepeatedSoundIsNotALanguage(text: String) {
        let english = (0..<12).map { "We left our shadows by the river number \($0)" }
        let sounds = (1...4).map { Array(repeating: text, count: $0).joined(separator: " ") }

        #expect(!LyricsTranslationDetection.needsTranslation(text, targetLanguage: "en"))
        #expect(!LyricsTranslationDetection.plan(for: english + sounds, targetLanguage: "en").hasTranslatableLines)
    }

    @Test func oneStrayForeignLineInAnEnglishSongShowsNoButton() {
        let english = (0..<12).map { "We left our shadows by the river number \($0)" }
        let plan = LyricsTranslationDetection.plan(
            for: english + ["La luz de la mañana entra despacio por la ventana"], targetLanguage: "en"
        )

        #expect(!plan.hasTranslatableLines)
    }

    @Test func aSpanishSongIsTranslatable() {
        let plan = LyricsTranslationDetection.plan(
            for: [
                "La luz de la mañana entra despacio por la ventana",
                "Las estrellas nos esperan al final del camino",
                "We left our shadows by the river",
            ], targetLanguage: "en")

        #expect(plan.hasTranslatableLines)
        #expect(plan.lines.map(\.index) == [0, 1])
    }

    @Test func spanishSongPlansEveryDistinctLineIncludingShortLines() {
        let lines = Self.spanishSong + ["Te quiero", "Ay, mi amor", "…", "123"]
        let plan = LyricsTranslationDetection.plan(for: lines, targetLanguage: "en")

        #expect(plan.lines.map(\.text) == Self.spanishSong)
        #expect(plan.lines.map(\.index) == Array(Self.spanishSong.indices))
        #expect(plan.lines.allSatisfy { $0.sourceLanguage == "es" })
    }

    @Test func spanishSongExcludesAConfidentEnglishLine() {
        let lines = Self.spanishSong + ["The morning light is coming through the window"]
        let plan = LyricsTranslationDetection.plan(for: lines, targetLanguage: "en-US")

        #expect(plan.lines.map(\.text) == Self.spanishSong)
        #expect(plan.lines.allSatisfy { $0.sourceLanguage == "es" })
    }

    /// Lyrics sources swap a few Latin letters for identical Cyrillic ones to mark their copies (an
    /// English song showed the translate button for "Bulgarian").
    @Test func lookAlikeCyrillicLettersInAnEnglishSongShowNoButton() {
        let english = [
            "We left our shadows by the river",
            "The morning light is coming through the window",
            "I keep your memory in every song I sing",
            "You always knew the way to bring me home",
            "We watched the city lights until the break of dawn",
            "There is a place for us beyond the rain",
            "Your Acqua di Giò on my pillow",
            "But you're already on a l\u{435}ash tonight",
            "Tonight we just pret\u{435}nd it's \u{0430}ll fine",
        ]
        let plan = LyricsTranslationDetection.plan(for: english, targetLanguage: "en")

        #expect(!plan.hasTranslatableLines)
    }

    @Test func lookAlikesReadAsLatinOnlyInsideLatinWords() {
        #expect(LyricsTranslationDetection.withoutLookAlikes("l\u{435}ash \u{0410}ll") == "leash All")
        // A word written wholly in Cyrillic stays Cyrillic, so a Russian song is still translatable.
        #expect(
            LyricsTranslationDetection.withoutLookAlikes("\u{43E}\u{43D}\u{430} \u{441}\u{43E}\u{43D}")
                == "\u{43E}\u{43D}\u{430} \u{441}\u{43E}\u{43D}")
        #expect(LyricsTranslationDetection.needsTranslation("Я люблю тебя, моя дорогая", targetLanguage: "en"))
    }

    @Test func repeatedBrandNameInAnEnglishSongShowsNoButton() {
        let english = [
            "We left our shadows by the river",
            "The morning light is coming through the window",
            "I keep your memory in every song I sing",
            "You always knew the way to bring me home",
            "We watched the city lights until the break of dawn",
            "There is a place for us beyond the rain",
        ]
        let plan = LyricsTranslationDetection.plan(
            for: english + Array(repeating: "Acqua di Giò", count: 4), targetLanguage: "en"
        )

        #expect(!plan.hasTranslatableLines)
    }

    @Test func repeatedForeignLineCountsOnceTowardTheThreshold() {
        let english = (0..<12).map { "We left our shadows by the river number \($0)" }
        let foreign = "La luz de la mañana entra despacio por la ventana"
        let plan = LyricsTranslationDetection.plan(
            for: english + Array(repeating: foreign, count: 4), targetLanguage: "en")

        #expect(!plan.hasTranslatableLines)
    }

    @Test func koreanSongPlansKoreanLinesAndExcludesEnglishLines() {
        let lines = [
            "작은 창문 너머로 내일을 불러",
            "The morning light is coming through the window",
            "별빛이 우리를 기다려",
            "We left our shadows by the river",
        ]
        let plan = LyricsTranslationDetection.plan(for: lines, targetLanguage: "en")

        #expect(plan.lines.map(\.index) == [0, 2])
        #expect(plan.lines.allSatisfy { $0.sourceLanguage == "ko" })
    }

    @Test func foreignScriptsKeepTheirSourceInASpanishSong() {
        let plan = LyricsTranslationDetection.plan(for: Self.spanishSong + ["평온한 오후", "星が待っている"], targetLanguage: "en")

        #expect(plan.lines.dropLast(2).allSatisfy { $0.sourceLanguage == "es" })
        #expect(plan.lines.suffix(2).map(\.sourceLanguage) == ["ko", "ja"])
    }

    @Test func oneKoreanLineIsEnoughInAnEnglishSong() {
        let english = (0..<20).map { "We left our shadows by the river number \($0)" }
        let plan = LyricsTranslationDetection.plan(for: english + ["평온한 오후"], targetLanguage: "en")

        #expect(plan.hasTranslatableLines)
        #expect(plan.lines.map(\.index) == [20])
    }

    /// In a song mixing English and Spanish, short and mixed lines judged alone would be skipped.
    @Test func mixedSongTranslatesShortAndMixedLinesThroughTheSongsWords() {
        let lines = [
            "I was walking down the empty street tonight",
            "Dancing with you until the morning light",
            "Tell me what you want me to do for you",
            "Quiero bailar contigo toda la noche",
            "Mi corazón te busca en la oscuridad",
            "Las estrellas nos esperan al final del camino",
            "Uno, dos, tres",
            "Oh, uno, dos, tres",
            "Come with me, después hablamos",
            "Ven conmigo, después hablamos",
            "We can fly away together, baby",
            "Yeah, yeah",
        ]
        let plan = LyricsTranslationDetection.plan(for: lines, targetLanguage: "en")

        #expect(plan.lines.map(\.index) == Array(3...9))
        #expect(plan.lines.allSatisfy { $0.sourceLanguage == "es" })
    }

    /// Romanized Hindi gets a different one-line guess per line; every line goes out under the song's main guess.
    @Test func romanizedLinesShareOneSourceLanguageAndSkipTheirEnglishGloss() {
        let lines = [
            "From today, all your roads are mine",
            "Aaj se teri saari raahein meri ho gayi",
            "From today, my heart is yours",
            "Aaj se mera dil tera ho gaya",
            "Oh, the stars in your eyes",
            "O teri aankhon ke jo taare hain",
            "From today, every night is yours",
            "Aaj se meri saari raatein teri ho gayi",
            "Oh, the song on your lips",
            "O tere honthon ka jo geet hai",
        ]
        let plan = LyricsTranslationDetection.plan(for: lines, targetLanguage: "en")

        #expect(plan.lines.map(\.index) == [1, 3, 5, 7, 9])
        #expect(Set(plan.lines.map(\.sourceLanguage)).count == 1)
    }

    @Test func groupsKeepSourceLanguagesAndOriginalIndicesSeparate() {
        let plan = LyricsTranslationPlan(
            targetLanguage: "en",
            lines: [
                .init(index: 0, text: "평온한 오후", sourceLanguage: "ko"),
                .init(index: 1, text: "Te quiero", sourceLanguage: "es"),
                .init(index: 2, text: "별빛이 우리를 기다려", sourceLanguage: "ko"),
            ])

        #expect(plan.groups.count == 2)
        #expect(plan.groups.map(\.sourceLanguage) == ["ko", "es"])
        #expect(plan.groups.map { $0.lines.map(\.index) } == [[0, 2], [1]])
    }

    @Test func undetectedLinesShareANilSourceGroup() {
        let plan = LyricsTranslationPlan(
            targetLanguage: "en",
            lines: [
                .init(index: 0, text: "Uncertain", sourceLanguage: nil),
                .init(index: 1, text: "평온한 오후", sourceLanguage: "ko"),
                .init(index: 2, text: "La lumière du matin", sourceLanguage: "fr"),
                .init(index: 3, text: "Les étoiles nous attendent", sourceLanguage: "fr"),
                .init(index: 4, text: "Uncertain again", sourceLanguage: nil),
            ])

        #expect(plan.groups.map(\.sourceLanguage) == [nil, "ko", "fr"])
        #expect(plan.groups.map { $0.lines.map(\.index) } == [[0, 4], [1], [2, 3]])
    }

    @Test func sourceGroupIsNilWhenNothingWasDetected() {
        let plan = LyricsTranslationPlan(
            targetLanguage: "en",
            lines: [
                .init(index: 0, text: "Uncertain", sourceLanguage: nil),
                .init(index: 1, text: "Also uncertain", sourceLanguage: nil),
            ])

        #expect(plan.groups.count == 1)
        #expect(plan.groups.first?.sourceLanguage == nil)
        #expect(plan.groups.first?.lines == plan.lines)
    }

    @Test func partialResultsKeepReturnedLinesMatchedByIdentifier() {
        let plan = LyricsTranslationPlan(
            targetLanguage: "en",
            lines: [
                .init(index: 1, text: "  평온한   오후  ", sourceLanguage: "ko"),
                .init(index: 3, text: "작은 창문 너머로 내일을 불러", sourceLanguage: "ko"),
                .init(index: 5, text: "별빛이 우리를 기다려", sourceLanguage: "ko"),
            ])
        let translations = plan.translations(from: [
            (clientIdentifier: "5", targetText: "The starlight waits for us"),
            (clientIdentifier: "1", targetText: "A peaceful afternoon"),
        ])

        #expect(translations == [1: "A peaceful afternoon", 5: "The starlight waits for us"])
    }

    @Test func invalidOrEmptyResponsesDoNotDiscardUsableResults() {
        let plan = LyricsTranslationPlan(
            targetLanguage: "en",
            lines: [
                .init(index: 1, text: "평온한 오후", sourceLanguage: "ko"),
                .init(index: 3, text: "별빛이 우리를 기다려", sourceLanguage: "ko"),
            ])
        let translations = plan.translations(from: [
            (clientIdentifier: nil, targetText: "No identifier"),
            (clientIdentifier: "line-one", targetText: "Invalid identifier"),
            (clientIdentifier: "99", targetText: "Unknown line"),
            (clientIdentifier: "3", targetText: " \n "),
            (clientIdentifier: "1", targetText: "A peaceful afternoon"),
        ])

        #expect(translations == [1: "A peaceful afternoon"])
    }

    @Test func noUsableResultsReturnAnEmptySuccess() {
        let plan = LyricsTranslationPlan(
            targetLanguage: "en",
            lines: [
                .init(index: 1, text: "평온한 오후", sourceLanguage: "ko")
            ])
        let empty = plan.translations(from: [])
        let unusable = plan.translations(from: [
            (clientIdentifier: "1", targetText: "  "),
            (clientIdentifier: nil, targetText: "No identifier"),
            (clientIdentifier: "99", targetText: "Unknown line"),
        ])

        #expect(empty.isEmpty)
        #expect(unusable.isEmpty)
    }

    @Test(arguments: ["acqua di gio!", " ACQUA\nDI GIO ", "Acqua—di—Giò…"])
    func unchangedTranslationsIgnoreCaseDiacriticsPunctuationAndWhitespace(response: String) {
        let plan = LyricsTranslationPlan(
            targetLanguage: "en",
            lines: [
                .init(index: 0, text: "Acqua di Giò", sourceLanguage: "it"),
                .init(index: 1, text: "Vuelve a mi lado", sourceLanguage: "es"),
            ])
        let translations = plan.translations(from: [
            (clientIdentifier: "0", targetText: response),
            (clientIdentifier: "1", targetText: "Come back to my side"),
        ])

        #expect(translations == [1: "Come back to my side"])
    }

    @Test func onlyANearIdenticalOneWordSwapIsNotATranslation() {
        let plan = LyricsTranslationPlan(
            targetLanguage: "en",
            lines: [
                .init(index: 0, text: "Mi amor eterno siempre", sourceLanguage: "es"),
                .init(index: 1, text: "O mere pin code ka number", sourceLanguage: "hi"),
                .init(index: 2, text: "Uno", sourceLanguage: "es"),
                .init(index: 3, text: "Go get a lightbulb, después hablamos", sourceLanguage: "es"),
                .init(index: 4, text: "No, no, adiós", sourceLanguage: "es"),
                .init(index: 5, text: "Uno, dos, tres", sourceLanguage: "es"),
                .init(index: 6, text: "Mi corazon es tuyo", sourceLanguage: "es"),
                .init(index: 7, text: "Baby, give it to me", sourceLanguage: "es"),
            ])
        let translations = plan.translations(from: [
            (clientIdentifier: "0", targetText: "Mi amour eterno siempre"),
            (clientIdentifier: "1", targetText: "Oh, my pin code number"),
            (clientIdentifier: "2", targetText: "One"),
            (clientIdentifier: "3", targetText: "Go get a lightbulb, we'll talk later"),
            (clientIdentifier: "4", targetText: "No, no, goodbye"),
            (clientIdentifier: "5", targetText: "Uno, dos, three"),
            (clientIdentifier: "6", targetText: "Mi corazón es tuyo"),
            (clientIdentifier: "7", targetText: "Baby, give it to me now"),
        ])

        #expect(
            translations == [
                1: "Oh, my pin code number", 2: "One", 3: "Go get a lightbulb, we'll talk later",
                4: "No, no, goodbye", 5: "Uno, dos, three", 7: "Baby, give it to me now",
            ])
    }

    @Test func distinctRequestsSupplyEveryRepeatedLine() {
        let lines = ["평온한 오후", "별빛이 우리를 기다려", "평온한 오후"]
        let plan = LyricsTranslationDetection.plan(for: lines, targetLanguage: "en")
        let translations = plan.translations(from: [(clientIdentifier: "0", targetText: "A peaceful afternoon")])

        #expect(plan.lines.map(\.index) == [0, 1])
        #expect(plan.expanding(translations, over: lines) == [0: "A peaceful afternoon", 2: "A peaceful afternoon"])
    }

    @Test func cacheKeySeparatesSongsTargetLanguagesAndAccounts() {
        let english = LyricsTranslationCacheKey(songID: "song-one", targetLanguage: "en")
        let same = LyricsTranslationCacheKey(songID: "song-one", targetLanguage: "en")
        let otherSong = LyricsTranslationCacheKey(songID: "song-two", targetLanguage: "en")
        let korean = LyricsTranslationCacheKey(songID: "song-one", targetLanguage: "ko")
        let account = LyricsTranslationCacheKey(songID: "song-one", targetLanguage: "en", accountID: UUID())

        #expect(english == same)
        #expect(english.fileName == same.fileName)
        #expect(Set([english, otherSong, korean, account]).count == 4)
        #expect(Set([english.fileName, otherSong.fileName, korean.fileName, account.fileName]).count == 4)
        #expect(english.fileName.hasSuffix(".json"))
    }

    @Test func cacheFileNamesCannotEscapeDirectoryOrCollideAtSeparators() {
        let traversal = LyricsTranslationCacheKey(songID: "../../a song/한글", targetLanguage: "en")
        let first = LyricsTranslationCacheKey(songID: "song:en", targetLanguage: "ko")
        let second = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en-ko")

        #expect(!traversal.fileName.contains("/"))
        #expect(!traversal.fileName.contains(".."))
        #expect(first.fileName != second.fileName)
    }

    @Test func translationsSurviveReopeningCacheInFolderWithSpace() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Translation cache \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "a song", targetLanguage: "en")
        let lines = ["평온한 Afternoon", "We left our shadows by the river", "(별빛이 우리를 기다려)"]
        let translations = [0: "A peaceful afternoon", 2: "(The starlight waits for us)"]
        let cache = LyricsTranslationCache(directory: directory)
        let initial = await cache.preparation(for: key, lines: lines)
        #expect(initial.translations == nil)
        try await cache.store(translations, for: key, lines: lines)

        let memory = await cache.preparation(for: key, lines: lines)
        let reopened = LyricsTranslationCache(directory: directory)
        let disk = await reopened.preparation(for: key, lines: lines)

        #expect(memory.translations == translations)
        #expect(disk.translations == translations)
        #expect(disk.plan == initial.plan)
        #expect(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(key.fileName).path(percentEncoded: false)))
    }

    @Test func changedLyricsAndDifferentLanguageDoNotReuseTranslations() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Translation versions \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let cache = LyricsTranslationCache(directory: directory)
        try await cache.store([0: "A peaceful afternoon"], for: key, lines: ["평온한 Afternoon"])

        let changed = await cache.preparation(for: key, lines: ["별빛이 우리를 기다려"])
        let otherLanguage = await cache.preparation(
            for: LyricsTranslationCacheKey(songID: "song", targetLanguage: "ko"), lines: ["평온한 Afternoon"]
        )
        let reopened = LyricsTranslationCache(directory: directory)
        let changedOnDisk = await reopened.preparation(for: key, lines: ["별빛이 우리를 기다려"])

        #expect(changed.translations == nil)
        #expect(otherLanguage.translations == nil)
        #expect(changedOnDisk.translations == nil)
    }

    @Test func partialTranslationsSurviveReopeningCache() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Partial translation cache \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "a song", targetLanguage: "en")
        let lines = ["평온한 오후", "별빛이 우리를 기다려"]
        let translations = [1: "The starlight waits for us"]
        let cache = LyricsTranslationCache(directory: directory)
        try await cache.store(translations, for: key, lines: lines)

        let reopened = LyricsTranslationCache(directory: directory)
        let prepared = await reopened.preparation(for: key, lines: lines)

        #expect(prepared.translations == translations)
        #expect(prepared.plan.lines.map(\.index) == [0, 1])
    }

    @Test func unchangedResultsCacheAnUnavailableVerdict() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Empty translation cache \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let lines = ["평온한 오후"]
        let cache = LyricsTranslationCache(directory: directory)
        let initial = await cache.preparation(for: key, lines: lines)
        #expect(initial.isAvailable)
        try await cache.store([0: "평온한 오후!"], for: key, lines: lines)

        let memory = await cache.preparation(for: key, lines: lines)
        let reopened = LyricsTranslationCache(directory: directory)
        let disk = await reopened.preparation(for: key, lines: lines)

        #expect(memory.translations == [:])
        #expect(disk.translations == [:])
        #expect(!memory.isAvailable)
        #expect(!disk.isAvailable)
    }

    @Test func oldCacheVersionDoesNotSupplyPlansOrTranslations() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Versioned translation cache \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let oldKey = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en", version: 1)
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let lines = ["평온한 오후"]
        let cache = LyricsTranslationCache(directory: directory)
        try await cache.store([0: "Old translation"], for: oldKey, lines: lines)

        let memory = await cache.preparation(for: key, lines: lines)
        let reopened = LyricsTranslationCache(directory: directory)
        let disk = await reopened.preparation(for: key, lines: lines)

        #expect(oldKey != key)
        #expect(oldKey.fileName != key.fileName)
        #expect(memory.translations == nil)
        #expect(disk.translations == nil)
        #expect(disk.plan.lines.map(\.index) == [0])
    }

    @Test func repeatedTranslationsSurviveReopeningCache() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Repeated translation cache \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let lines = ["평온한 오후", "별빛이 우리를 기다려", "평온한 오후"]
        let cache = LyricsTranslationCache(directory: directory)
        try await cache.store([0: "A peaceful afternoon"], for: key, lines: lines)

        let reopened = LyricsTranslationCache(directory: directory)
        let disk = await reopened.preparation(for: key, lines: lines)

        #expect(disk.translations == [0: "A peaceful afternoon", 2: "A peaceful afternoon"])
        #expect(disk.plan.lines.map(\.index) == [0, 1])
    }
}
