import Testing

struct ListeningImportFormattingTests {
    @Test func statesReadAsWords() {
        #expect(ListeningImportFormatting.status("2") == "Importing")
        #expect(ListeningImportFormatting.status("3") == "Done")
        #expect(ListeningImportFormatting.status("Completed") == "Done")
    }

    @Test func formatsReadAsTheirService() {
        #expect(ListeningImportFormatting.source("spotify-extended-streaming-history") == "Spotify")
        #expect(ListeningImportFormatting.source("lastfm-recent-tracks") == "Last.fm")
        #expect(ListeningImportFormatting.source("koito-export-v1") == "Koito")
    }

    @Test func unknownValuesShowNothing() {
        #expect(ListeningImportFormatting.status("9") == nil && ListeningImportFormatting.status(nil) == nil)
        #expect(ListeningImportFormatting.source("future-source") == nil)
        #expect(ListeningImportFormatting.source(nil) == nil)
    }
}
