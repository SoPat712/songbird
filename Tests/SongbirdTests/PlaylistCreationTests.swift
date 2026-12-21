import Foundation
import SongbirdModels
import Testing

@MainActor
struct PlaylistCreationTests {
    private let before = PlaylistSummary(id: "old", name: "Road Trip", songCount: 3, duration: 600)
    private let made = PlaylistSummary(id: "new", name: "Road Trip", songCount: 0, duration: 0)

    /// The server made the playlist and the answer was lost: it is found, and not reported as a failure.
    @Test func aCreateWhoseAnswerWasLostIsFound() async throws {
        let result = try await PlaylistCreation().create(
            named: "Road Trip", accountID: nil, known: ["old"], list: { [before, made] },
            make: { throw URLError(.timedOut) })
        #expect(result.playlist.id == "new" && result.wasFound)
    }

    /// Still offline when it was looked for: trying the same name again finds it, and makes no second one.
    @Test func tryingAgainDoesNotMakeASecond() async throws {
        let creation = PlaylistCreation()
        await #expect(throws: URLError.self) {
            try await creation.create(
                named: "Road Trip", accountID: nil, known: ["old"],
                list: { throw URLError(.notConnectedToInternet) }, make: { throw URLError(.networkConnectionLost) })
        }
        var makes = 0
        let result = try await creation.create(
            named: "Road Trip", accountID: nil, known: ["old", "new"], list: { [before, made] },
            make: {
                makes += 1
                return made
            })
        #expect(result.playlist.id == "new" && makes == 0)
    }

    @Test func aCreateThatNeverArrivedStillFails() async {
        await #expect(throws: URLError.self) {
            try await PlaylistCreation().create(
                named: "Road Trip", accountID: nil, known: ["old"], list: { [before] },
                make: { throw URLError(.timedOut) })
        }
    }

    /// A second playlist of a name is allowed when the first create was answered.
    @Test func theSameNameTwiceOnPurposeIsMadeTwice() async throws {
        let result = try await PlaylistCreation().create(
            named: "Road Trip", accountID: nil, known: ["old"], list: { [before] }, make: { made })
        #expect(result.playlist.id == "new" && !result.wasFound)
    }
}
