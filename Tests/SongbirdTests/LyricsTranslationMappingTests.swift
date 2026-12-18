import Foundation
import Testing

struct LyricsTranslationMappingTests {
    @Test func positionsAndSourceTextMustBothMatchIgnoringWhitespaceAndCase() {
        let translations = LyricsTranslationMapping.translations(
            from: [
                (index: 2, source: "BUENAS\nNOCHES", text: "Good night"),
                (index: 0, source: "  HOLA\t mundo ", text: "Hello world"),
                (index: 1, source: "A different verse", text: "Wrong version"),
                (index: 3, source: "…", text: nil),
            ], over: ["Hola mundo", "Otra canción", "Buenas noches", "…"])

        #expect(translations == [0: "Hello world", 2: "Good night"])
    }

    @Test func shorterResponseLeavesMissingLinesForTheDevice() {
        let translations = LyricsTranslationMapping.translations(
            from: [
                (index: 1, source: "Buenas noches", text: "Good night")
            ], over: ["Hola mundo", "Buenas noches", "Hasta mañana"])

        #expect(translations == [1: "Good night"])
    }

    @Test func longerResponseIgnoresIndicesOutsideTheLyrics() {
        let translations = LyricsTranslationMapping.translations(
            from: [
                (index: -1, source: "Hola", text: "Before"),
                (index: 0, source: "Hola", text: "Hello"),
                (index: 1, source: "Hola", text: "After"),
                (index: Int.max, source: "Hola", text: "Far after"),
            ], over: ["Hola"])

        #expect(translations == [0: "Hello"])
    }

    @Test func matchingDoesNotIgnorePunctuationOrDiacritics() {
        let translations = LyricsTranslationMapping.translations(
            from: [
                (index: 0, source: "Adios", text: "Goodbye"),
                (index: 1, source: "Hola", text: "Hello"),
            ], over: ["Adiós", "¡Hola!"])

        #expect(translations.isEmpty)
    }

    @Test func serverResultsAreNotFilteredOrPropagatedToOtherOccurrences() {
        let translations = LyricsTranslationMapping.translations(
            from: [
                (index: 0, source: "Hola mundo", text: "Hola mundo"),
                (index: 2, source: "Baby give it to me", text: "Baby give it to me now"),
            ], over: ["Hola mundo", "Hola mundo", "Baby give it to me"])

        #expect(translations == [0: "Hola mundo", 2: "Baby give it to me now"])
    }

    @Test func fallbackKeepsMissingOccurrencesAndServerResultsWinWhenMerged() {
        let lines = ["평온한 오후", "별빛이 우리를 기다려", "평온한 오후"]
        let plan = LyricsTranslationPlan(
            targetLanguage: "en",
            lines: [
                .init(index: 0, text: lines[0], sourceLanguage: "ko"),
                .init(index: 1, text: lines[1], sourceLanguage: "ko"),
            ])
        let server = [0: "A calm afternoon"]
        let fallback = plan.excluding(server, over: lines)
        let device = fallback.expanding([2: "A peaceful afternoon"], over: lines)

        #expect(fallback.lines.map(\.index) == [1, 2])
        #expect(device.merging(server) { _, server in server } == [0: "A calm afternoon", 2: "A peaceful afternoon"])
    }
}
