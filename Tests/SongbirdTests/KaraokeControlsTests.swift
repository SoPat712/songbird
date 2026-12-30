import Foundation
import Persistence
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.serialized, .patientLimit)
@MainActor
struct KaraokeControlsTests {
    @Test func verticalMappingRunsFromOriginalAtTheTopToRemovedAtTheBottom() {
        #expect(KaraokeControlsState.level(at: 0, height: 180) == 1)
        #expect(KaraokeControlsState.level(at: 45, height: 180) == 0.75)
        #expect(KaraokeControlsState.level(at: 90, height: 180) == 0.5)
        #expect(KaraokeControlsState.level(at: 180, height: 180) == 0)
        #expect(KaraokeControlsState.level(at: -50, height: 180) == 1)
        #expect(KaraokeControlsState.level(at: 250, height: 180) == 0)
        #expect(KaraokeControlsState.level(at: .nan, height: 180) == 0)
        #expect(KaraokeControlsState.level(at: 50, height: 0) == 0)
    }

    @Test func vocalsStartAtFortyPercentAndAllFourLevelsSurviveTurningOff() {
        let controls = KaraokeControlsState(modelAvailable: true)
        controls.tapMicrophone()
        #expect(controls.levels == KaraokeSettings(vocals: 0.4))
        controls.setLevel(0.25, for: .vocals)
        controls.setLevel(0.5, for: .drums)
        controls.setLevel(0.75, for: .bass)
        controls.setLevel(0, for: .other)
        // A second tap only closes the mixer; touch and hold turns karaoke off.
        controls.tapMicrophone()
        #expect(controls.isOn)
        #expect(!controls.showsSliders)
        controls.holdMicrophone()
        #expect(!controls.isOn)
        #expect(!controls.showsSliders)
        controls.tapMicrophone()
        #expect(controls.isOn)
        #expect(controls.levels == KaraokeSettings(vocals: 0.25, drums: 0.5, bass: 0.75, other: 0))
        controls.tapMicrophone()
    }

    /// Removing the model in Settings left the mic showing with nothing behind it.
    @Test func removingTheModelTurnsKaraokeOffAndTakesTheMicAway() {
        let controls = KaraokeControlsState(modelAvailable: true)
        controls.tapMicrophone()
        #expect(controls.isOn)

        controls.modelWasRemoved()
        #expect(!controls.modelAvailable)
        #expect(!controls.isOn)
        #expect(!controls.showsSliders)
        #expect(!controls.offersPreviousMix)
    }

    /// The mixer closed after four seconds while someone using VoiceOver was still on the way to its sliders.
    @Test func theMixerWaitsForSomeoneMovingBetweenControlsOneAtATime() async throws {
        let quick = KaraokeControlsState(modelAvailable: true)
        let patient = KaraokeControlsState(modelAvailable: true, staysOpen: { true })
        quick.tapMicrophone()
        patient.tapMicrophone()
        #expect(quick.hidesByItself)
        #expect(!patient.hidesByItself)
        #expect(patient.showsSliders)
        patient.tapMicrophone()
        #expect(!patient.showsSliders)
    }

    @Test func aSongChangeTurnsKaraokeOffAndATapBringsThePreviousMixBack() {
        let controls = KaraokeControlsState(modelAvailable: true)
        controls.tapMicrophone()
        controls.setLevel(0.25, for: .vocals)
        controls.setLevel(0.5, for: .drums)

        controls.songDidChange()
        #expect(!controls.isOn)
        #expect(controls.offersPreviousMix)

        controls.tapMicrophone()
        #expect(controls.isOn)
        #expect(!controls.offersPreviousMix)
        #expect(controls.levels == KaraokeSettings(vocals: 0.25, drums: 0.5))
    }

    @Test func karaokeThatStaysOnGoesOnUntilItIsTurnedOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "karaoke-\(UUID().uuidString)"))
        let controls = KaraokeControlsState(modelAvailable: true, defaults: defaults)
        #expect(!controls.staysOn)
        controls.tapMicrophone()
        controls.setStaysOn(true)
        controls.setLevel(0.25, for: .vocals)
        controls.songDidChange()
        controls.songDidChange()
        #expect(controls.isOn)
        #expect(!controls.offersPreviousMix)
        #expect(controls.levels == KaraokeSettings(vocals: 0.25))

        controls.holdMicrophone()
        controls.songDidChange()
        #expect(!controls.isOn)

        // The choice is remembered, karaoke itself is not.
        let next = KaraokeControlsState(modelAvailable: true, defaults: defaults)
        #expect(next.staysOn)
        next.songDidChange()
        #expect(!next.isOn)
        next.tapMicrophone()
        next.setStaysOn(false)
        #expect(next.isOn)
        next.songDidChange()
        #expect(!next.isOn)
        #expect(!KaraokeControlsState(modelAvailable: true, defaults: defaults).staysOn)
    }

    /// One song that can't be split, or that isn't all on the phone while there is no service, doesn't end it.
    @Test func karaokeThatStaysOnComesBackAfterASongItCouldNotRunFor() throws {
        let defaults = try #require(UserDefaults(suiteName: "karaoke-\(UUID().uuidString)"))
        let controls = KaraokeControlsState(modelAvailable: true, defaults: defaults)
        controls.setStaysOn(true)
        controls.modelStateOverride = .ready
        controls.tapMicrophone()
        controls.modelStateOverride = .failed
        controls.modelStateDidChange()
        #expect(!controls.isOn)
        #expect(controls.showsFailure)

        controls.modelStateOverride = .ready
        controls.needsConnectionOverride = true
        controls.songDidChange()
        #expect(!controls.isOn)
        controls.needsConnectionOverride = false
        controls.songDidChange()
        #expect(controls.isOn)
        #expect(!controls.showsFailure)
        // It comes back without opening the mixer over the lyrics.
        #expect(!controls.showsSliders)
    }

    /// A page told it about the next song before, and pages aren't updated in the background.
    @Test(arguments: [false, true])
    func theNextSongIsNoticedWithoutAPage(staysOn: Bool) async throws {
        let songs = (0..<2).map {
            PlayableTrack(id: "sung-\($0)", title: "Song \($0)", artist: "Artist", duration: 30)
        }
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        await fixture.controller.waitForQueueRestoration()
        fixture.controller.play(songs)
        let defaults = try #require(UserDefaults(suiteName: "karaoke-\(UUID().uuidString)"))
        let controls = KaraokeControlsState(player: fixture.controller, modelAvailable: true, defaults: defaults)
        controls.followPlayer()
        controls.setStaysOn(staysOn)
        controls.tapMicrophone()
        let first = fixture.controller.currentTrack?.id
        #expect(controls.isOn)

        fixture.controller.next()
        for _ in 0..<200 where fixture.controller.currentTrack?.id == first || controls.isOn != staysOn {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.controller.currentTrack?.id != first)
        #expect(controls.isOn == staysOn)
        #expect((fixture.controller.karaoke != nil) == staysOn)
        #expect(controls.offersPreviousMix == !staysOn)
    }

    /// The sliders once opened over the mic's spinner while the model loaded.
    @Test func whileTheModelLoadsTheMicShowsProgressAndTheSlidersOpenWhenItIsReady() {
        let controls = KaraokeControlsState(modelAvailable: true)
        let loading = KaraokeModelState.loading
        controls.modelStateOverride = loading
        controls.tapMicrophone()
        #expect(controls.isOn)
        #expect(controls.isLoading)
        #expect(!controls.showsSliders)

        controls.modelStateOverride = .ready
        controls.modelStateDidChange()
        #expect(controls.showsSliders)
        #expect(!controls.isExpanded)
        controls.tapMicrophone()
    }

    @Test func aTapWhileTheModelLoadsCancels() {
        let controls = KaraokeControlsState(modelAvailable: true)
        controls.modelStateOverride = .loading
        controls.tapMicrophone()
        controls.tapMicrophone()
        #expect(!controls.isOn)

        controls.modelStateOverride = .ready
        controls.modelStateDidChange()
        #expect(!controls.showsSliders)
    }

    @Test(arguments: [false, true])
    func hidingThePanelWhileLoadingKeepsTheMixWithoutReopeningWhenReady(expanded: Bool) {
        let controls = KaraokeControlsState(modelAvailable: true)
        controls.modelStateOverride = .loading
        controls.setLevel(0.4, for: .vocals)
        if expanded { controls.showAllStems() } else { controls.tapMicrophone() }

        controls.hideSliders()
        controls.modelStateOverride = .ready
        controls.modelStateDidChange()
        #expect(controls.isOn)
        #expect(!controls.showsSliders)
        #expect(!controls.isExpanded)
        #expect(controls.levels.vocals == 0.4)

        controls.tapMicrophone()
        #expect(controls.isOn)
        #expect(controls.showsSliders)
        #expect(controls.levels.vocals == 0.4)
        controls.tapMicrophone()
    }

    @Test func guitarAndPianoSlidersOnlyWithASixSourceModel() {
        #expect(KaraokeControlsState(modelAvailable: true).stems == [.vocals, .drums, .bass, .other])
        let six = KaraokeControlsState(modelAvailable: true, sourceCount: 6)
        #expect(six.stems == [.vocals, .drums, .bass, .other, .guitar, .piano])
        six.tapMicrophone()
        six.setLevel(0.3, for: .guitar)
        six.setLevel(0.6, for: .piano)
        #expect(six.levels.guitar == 0.3)
        #expect(six.levels.piano == 0.6)
        six.tapMicrophone()
    }

    @Test func aSongChangeWithKaraokeOffOffersNothing() {
        let controls = KaraokeControlsState(modelAvailable: true)
        controls.songDidChange()

        #expect(!controls.isOn)
        #expect(!controls.offersPreviousMix)
    }

    @Test func sourceLevelsAreClampedAndInvalidChangesAreIgnored() {
        let controls = KaraokeControlsState(modelAvailable: true)
        controls.setLevel(-1, for: .vocals)
        controls.setLevel(2, for: .drums)
        controls.setLevel(0.5, for: .bass)
        controls.setLevel(.nan, for: .bass)
        controls.setLevel(.infinity, for: .other)
        #expect(controls.levels == KaraokeSettings(vocals: 0, drums: 1, bass: 0.5, other: 1))
    }

    @Test func absentModelHidesTheMicrophoneAndCannotActivate() {
        let controls = KaraokeControlsState()
        controls.lyricsDidAppear()
        controls.tapMicrophone()
        controls.showAllStems()
        #expect(!controls.modelAvailable)
        #expect(!controls.isOn)
        #expect(!controls.showsSliders)
        #expect(!controls.isExpanded)
        #expect(controls.toggleFeedback == 0)
    }

    @Test func hiddenPanelReopensOnATapAndAHoldTurnsKaraokeOff() {
        let controls = KaraokeControlsState(modelAvailable: true)
        controls.showAllStems()
        #expect(controls.isExpanded)
        controls.collapse()
        #expect(!controls.isExpanded)
        controls.hideSliders()
        #expect(controls.isOn)
        #expect(!controls.showsSliders)
        controls.tapMicrophone()
        #expect(controls.isOn)
        #expect(controls.showsSliders)
        #expect(!controls.isExpanded)
        controls.tapMicrophone()
        #expect(controls.isOn)
        #expect(!controls.showsSliders)
        controls.holdMicrophone()
        #expect(!controls.isOn)
    }

    @Test(arguments: [false, true])
    func mixChangesNeverChangeTheTransport(paused: Bool) async throws {
        let song = PlayableTrack(id: "karaoke-song", title: "Song", artist: "Artist", duration: 30)
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        await fixture.controller.waitForQueueRestoration()
        fixture.audio.useKaraokeSeparator { samples in
            let silence = StereoStem(
                left: [Float](repeating: 0, count: samples.left.count),
                right: [Float](repeating: 0, count: samples.right.count)
            )
            return StemMix(drums: silence, bass: silence, other: silence, vocals: samples)
        }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        fixture.controller.seek(to: 5)
        if paused { fixture.controller.pause() }

        let status = fixture.controller.status
        let position = fixture.controller.position
        let engineStatus = fixture.audio.status
        let enginePosition = fixture.audio.position
        let timingAnchor = fixture.audio.timingAnchor
        let playbackID = fixture.controller.playbackID
        let seekRevision = fixture.controller.seekRevision
        let isPlaying = fixture.controller.isPlaying
        let controls = KaraokeControlsState(player: fixture.controller, modelAvailable: true)

        controls.lyricsDidAppear()
        controls.tapMicrophone()
        #expect(fixture.controller.karaoke == KaraokeSettings(vocals: 0.4))
        controls.setLevel(0.4, for: .vocals)
        controls.expand()
        controls.setLevel(0.6, for: .drums)
        #expect(fixture.controller.karaoke == KaraokeSettings(vocals: 0.4, drums: 0.6))
        controls.hideSliders()
        controls.tapMicrophone()
        #expect(fixture.controller.karaoke == controls.levels)
        controls.holdMicrophone()
        #expect(fixture.controller.karaoke == nil)
        #expect(fixture.controller.status == status)
        #expect(fixture.controller.position == position)
        #expect(fixture.controller.isPlaying == isPlaying)
        #expect(fixture.controller.playbackID == playbackID)
        #expect(fixture.controller.seekRevision == seekRevision)
        #expect(fixture.audio.status == engineStatus)
        #expect(fixture.audio.position == enginePosition)
        #expect(fixture.audio.timingAnchor == timingAnchor)

        controls.tapMicrophone()
        #expect(fixture.controller.karaoke == KaraokeSettings(vocals: 0.4, drums: 0.6))
        controls.tapMicrophone()
    }

    @Test func theModelLoadsEarlyOnlyWhenTheListenerAsks() throws {
        let defaults = try #require(UserDefaults(suiteName: "karaoke-preload-\(UUID().uuidString)"))
        #expect(!KaraokeControlsState(modelAvailable: true, defaults: defaults).preloads)
        let controls = KaraokeControlsState(modelAvailable: true, defaults: defaults)
        controls.lyricsDidAppear()
        controls.tapMicrophone()
        #expect(!controls.preloads)
        defaults.set(true, forKey: KaraokeControlsState.preloadKey)
        #expect(KaraokeControlsState(modelAvailable: true, defaults: defaults).preloads)
    }

    @Test func failedPreparationShowsAnErrorAndLeavesKaraokeOff() throws {
        let fixture = try PlayerRegressionFixture()
        defer { fixture.cleanUp() }
        let controls = KaraokeControlsState(
            player: fixture.controller, modelAvailable: true, preparationFailed: true
        )
        controls.tapMicrophone()
        #expect(controls.showsFailure)
        #expect(controls.failureFeedback == 1)
        #expect(!controls.isOn)
        #expect(!controls.showsSliders)
        #expect(fixture.controller.karaoke == nil)
        #expect(fixture.controller.status == .idle)
        #expect(fixture.controller.position == 0)
    }

    @Test func withNoServiceAndTheSongNotAllOnThePhoneTheMicSaysKaraokeNeedsTheWholeSong() {
        let controls = KaraokeControlsState(modelAvailable: true)
        controls.modelStateOverride = .ready
        controls.needsConnectionOverride = true
        controls.tapMicrophone()
        #expect(controls.showsFailure)
        #expect(controls.failureNeedsConnection)
        #expect(controls.failureFeedback == 1)
        #expect(!controls.isOn)
        #expect(!controls.showsSliders)

        // Back online, or once the whole song is here, the same tap starts it.
        controls.needsConnectionOverride = false
        controls.tapMicrophone()
        #expect(controls.isOn)
        #expect(controls.showsSliders)
        #expect(!controls.showsFailure)
        #expect(!controls.failureNeedsConnection)
    }

    @Test func losingServiceWhileKaraokeIsOnLeavesTheMixAlone() {
        let controls = KaraokeControlsState(modelAvailable: true)
        controls.modelStateOverride = .ready
        controls.tapMicrophone()
        controls.hideSliders()
        controls.needsConnectionOverride = true
        controls.tapMicrophone()
        #expect(controls.isOn)
        #expect(controls.showsSliders)
        #expect(!controls.failureNeedsConnection)
    }

    @Test func aSeparationFailureTurnsOffTheMixAndKeepsTheSongPlaying() async throws {
        let song = PlayableTrack(id: "failed-stems", title: "Song", artist: "Artist", duration: 30)
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        await fixture.controller.waitForQueueRestoration()
        fixture.audio.useKaraokeSeparator { _ in throw StemSeparationError.invalidLength }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        let controls = KaraokeControlsState(player: fixture.controller, modelAvailable: true)
        let position = fixture.controller.position
        controls.tapMicrophone()
        try await fixture.audio.prepareKaraokeForRendering()
        #expect(fixture.controller.karaokeModelState == .failed)
        controls.modelStateDidChange()
        #expect(controls.showsFailure)
        #expect(!controls.isOn)
        #expect(fixture.controller.karaoke == nil)
        // Rendering may move the song from buffering to playing; it must never stop it or jump back.
        #expect([.playing, .buffering].contains(fixture.controller.status))
        #expect(fixture.controller.position >= position)
    }
}
