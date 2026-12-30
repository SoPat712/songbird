import Testing

@testable import PlaybackEngine

struct SourceChangesTests {
    @Test func onlyASourceThatWasGivenUpCounts() {
        func note(_ event: String, _ song: String?) {
            EngineDiagnostics.record(event, songID: song, position: 0, "")
        }
        note("source-changed", "taken-over")
        #expect(SourceChanges.timesGivenUp(for: "taken-over") == 0)
        note("source-failed", "given-up")
        note("source-given-up", "given-up")
        note("source-given-up", nil)
        #expect(SourceChanges.timesGivenUp(for: "given-up") == 2)
    }
}
