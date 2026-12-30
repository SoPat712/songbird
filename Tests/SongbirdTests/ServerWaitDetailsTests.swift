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

    /// The server's answer for a song no service could serve, as its route sends it.
    @Test func theServersFailedAnswerNamesTheBusyServices() throws {
        let json = Data(
            """
            {"playbackId":"3f2a","delivered":null,"serving":null,"trackId":"ext-deezer-song-42",
             "startedAt":"2026-12-18T18:40:12.5+00:00","outcome":"failed","retryAfterSeconds":19,"attempts":[
              {"providerId":"deezer","providerName":"Deezer","outcome":"rate-limited","retryAfterSeconds":30,
               "at":"2026-12-18T18:40:11.9+00:00"},
              {"providerId":"qobuz","providerName":"Qobuz","outcome":"paused","retryAfterSeconds":20,
               "at":"2026-12-18T18:40:12.1+00:00"}]}
            """.utf8)
        let attempts = try #require(try AllstarrPlaybackAttempts(status: json))
        #expect(attempts.failed)
        #expect(attempts.retryAfterSeconds == 19)
        #expect(attempts.attempts.map(\.retryAfterSeconds) == [30, 20])
        #expect(ServerWaitSummary.text(attempts) == "Deezer and Qobuz are busy")
    }

    /// A song that played after a service failed lists that service, but there's nothing to wait for.
    @Test func theServersPlayedAnswerSaysNothing() throws {
        let json = Data(
            """
            {"playbackId":"9b1c","delivered":{"format":"flac","codec":"flac","bitrate":905000,"sampleRate":44100,
             "bitDepth":16,"lossless":true},"serving":null,"provider":{"id":"qobuz","name":"Qobuz",
             "iconUrl":"/allstarr/v1/providers/qobuz/icon","glyphUrl":"/allstarr/v1/providers/qobuz/glyph"},
             "cached":false,"trackId":"ext-deezer-song-42","startedAt":"2026-12-18T18:40:12.5+00:00","outcome":"played",
             "attempts":[{"providerId":"deezer","providerName":"Deezer","outcome":"timed-out",
              "at":"2026-12-18T18:40:11.9+00:00"}]}
            """.utf8)
        let attempts = try #require(try AllstarrPlaybackAttempts(status: json))
        #expect(!attempts.failed)
        #expect(attempts.attempts == [.init(providerId: "deezer", providerName: "Deezer", outcome: .timedOut)])
        #expect(attempts.isSettled)
        #expect(attempts.provider?.name == "Qobuz")
        #expect(ServerWaitSummary.text(attempts) == nil)
    }

    /// Right after the stream's first answer the server doesn't know yet how the playback goes.
    @Test func anEarlyAnswerIsNotSettled() throws {
        let attempts = try #require(
            try AllstarrPlaybackAttempts(status: Data(#"{"delivered": null, "attempts": []}"#.utf8)))
        #expect(!attempts.isSettled)
        #expect(attempts.provider == nil)
    }

    /// The server leaves the attempts out where no service failed, which is an answer too.
    @Test func aPlaybackNoServiceFailedForIsSettled() throws {
        let json = Data(#"{"outcome": "played", "provider": {"id": "deezer", "name": "Deezer"}}"#.utf8)
        let attempts = try #require(try AllstarrPlaybackAttempts(status: json))
        #expect(attempts.isSettled && !attempts.failed && attempts.attempts.isEmpty)
        #expect(attempts.provider?.id == "deezer")
        #expect(ServerWaitSummary.text(attempts) == nil)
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
                .init(providerId: "ytmusic", providerName: "YouTube Music", outcome: .paused),
                .init(providerId: "deezer", providerName: "Deezer", outcome: .paused),
            ])
        #expect(ServerWaitSummary.text(attempts) == "Deezer and YouTube Music are busy")
        #expect(ServerWaitSummary.text(failed(.rateLimited)) == "Tidal is busy")
    }

    /// "Busy" is said only of a service that turned the server away for asking too much.
    @Test(arguments: [AllstarrPlaybackAttempts.Attempt.Outcome.blocked, .timedOut, .unavailable])
    func aServiceThatIsDownIsNotCalledBusy(_ outcome: AllstarrPlaybackAttempts.Attempt.Outcome) {
        #expect(ServerWaitSummary.text(failed(outcome)) == "Tidal isn't available")
        let two = AllstarrPlaybackAttempts(
            failed: true,
            attempts: [
                .init(providerId: "deezer", providerName: "Deezer", outcome: .rateLimited),
                .init(providerId: "tidal", providerName: "Tidal", outcome: outcome),
            ])
        #expect(ServerWaitSummary.text(two) == "Deezer and Tidal aren't available")
    }

    @Test func aFileThatCantBePlayedIsNamedAsThat() throws {
        let json = Data(
            #"{"outcome": "failed", "attempts": [{"providerId": "a", "providerName": "Tidal", "outcome": "unplayable"}]}"#
                .utf8)
        #expect(
            ServerWaitSummary.text(try #require(try AllstarrPlaybackAttempts(status: json)))
                == "Tidal's file won't play")
    }

    private func failed(_ outcome: AllstarrPlaybackAttempts.Attempt.Outcome) -> AllstarrPlaybackAttempts {
        AllstarrPlaybackAttempts(
            failed: true, attempts: [.init(providerId: "tidal", providerName: "Tidal", outcome: outcome)])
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
