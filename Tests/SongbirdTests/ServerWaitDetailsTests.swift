import Foundation
import ServerKit
import Testing

struct ServerWaitDetailsTests {
    /// The shape the server sends for a song no service could serve, in the order it tried them.
    @Test func aFailedPlaybacksAttemptsAreRead() throws {
        let json = Data(
            """
            {"outcome": "failed", "retryAfterSeconds": 29.2, "attempts": [
              {"providerId": "deezer", "providerName": "Deezer", "outcome": "rate-limited", "retryAfterSeconds": 30,
               "at": "2026-12-18T13:55:15Z"},
              {"providerId": "ytmusic", "providerName": "YouTube Music", "outcome": "blocked", "at": "2026-12-18T13:55:16Z"},
              {"providerId": "tidal", "providerName": "Tidal", "outcome": "something-new", "at": "2026-12-18T13:55:17Z"},
              {"providerName": "No id"}
            ]}
            """.utf8)
        let attempts = try #require(try AllstarrPlaybackAttempts(status: json))
        #expect(attempts.failed)
        #expect(attempts.retryAfterSeconds == 30)
        #expect(
            attempts.attempts == [
                .init(providerId: "deezer", providerName: "Deezer", outcome: .rateLimited, retryAfterSeconds: 30),
                .init(providerId: "ytmusic", providerName: "YouTube Music", outcome: .blocked),
                // An outcome this build doesn't know reads as a failure, not an error.
                .init(providerId: "tidal", providerName: "Tidal", outcome: .unavailable),
            ])
    }

    /// A playback answer without attempts (a server before the feature) has none to show.
    @Test func anAnswerWithoutAttemptsHasNone() throws {
        #expect(try AllstarrPlaybackAttempts(status: Data(#"{"provider": {"id": "deezer"}}"#.utf8)) == nil)
    }

    @Test func busyServicesAreNamed() {
        let attempts = AllstarrPlaybackAttempts(
            failed: true,
            attempts: [
                .init(providerId: "deezer", providerName: "Deezer", outcome: .rateLimited),
                .init(providerId: "ytmusic", providerName: "YouTube Music", outcome: .blocked),
                .init(providerId: "deezer", providerName: "Deezer", outcome: .paused),
            ])
        #expect(ServerWaitSummary.text(attempts) == "Deezer and YouTube Music are busy")
        let one = AllstarrPlaybackAttempts(
            failed: true, attempts: [.init(providerId: "tidal", providerName: "Tidal", outcome: .timedOut)])
        #expect(ServerWaitSummary.text(one) == "Tidal is busy")
    }

    @Test func aSongNoServiceHasSaysSo() {
        let attempts = AllstarrPlaybackAttempts(
            failed: true,
            attempts: [
                .init(providerId: "deezer", providerName: "Deezer", outcome: .notFound),
                .init(providerId: "tidal", providerName: "Tidal", outcome: .notFound),
            ])
        #expect(ServerWaitSummary.text(attempts) == "Not found on Deezer or Tidal")
    }

    @Test func mixedAnswersListWhatWasTried() {
        let attempts = AllstarrPlaybackAttempts(
            failed: true,
            attempts: [
                .init(providerId: "deezer", providerName: "Deezer", outcome: .rateLimited),
                .init(providerId: "tidal", providerName: "Tidal", outcome: .notFound),
            ])
        #expect(ServerWaitSummary.text(attempts) == "Tried Deezer and Tidal")
    }

    /// A playback that played after earlier services failed, or one with no attempts, says nothing.
    @Test func onlyAFailedPlaybackIsSummed() {
        let played = AllstarrPlaybackAttempts(
            failed: false, attempts: [.init(providerId: "deezer", providerName: "Deezer", outcome: .rateLimited)])
        #expect(ServerWaitSummary.text(played) == nil)
        #expect(ServerWaitSummary.text(AllstarrPlaybackAttempts(failed: true, attempts: [])) == nil)
    }
}
