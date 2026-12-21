import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

/// A karaoke failure is not for good: the next tap tries again.
@Suite(.patientLimit)
@MainActor
struct KaraokeRetryTests {
    @Test func aTapAfterAFailureTriesAgain() async throws {
        let song = PlayableTrack(id: "song", title: "Song", artist: "Artist", duration: 30)
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        await fixture.controller.waitForQueueRestoration()
        fixture.audio.useKaraokeSeparator { _ in throw StemSeparationError.invalidLength }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        let controls = KaraokeControlsState(player: fixture.controller, modelAvailable: true)
        controls.tapMicrophone()
        try await fixture.audio.prepareKaraokeForRendering()
        controls.modelStateDidChange()
        #expect(controls.showsFailure)
        #expect(!controls.isOn)

        controls.tapMicrophone()
        #expect(controls.isOn)
        #expect(!controls.showsFailure)
        #expect(fixture.controller.karaoke != nil)
    }
}
