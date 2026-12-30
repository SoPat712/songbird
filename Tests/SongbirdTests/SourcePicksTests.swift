import Foundation
import Testing

@MainActor
struct SourcePicksTests {
    /// A server that answers when it is told to.
    @MainActor
    private final class SlowSave {
        private var result: Result<Void, any Error>?
        private var waiting: CheckedContinuation<Void, any Error>?

        func answer() async throws {
            if let result { return try result.get() }
            try await withCheckedThrowingContinuation { waiting = $0 }
        }

        func finish(_ result: Result<Void, any Error> = .success(())) {
            self.result = result
            waiting?.resume(with: result)
            waiting = nil
        }
    }

    private struct Refused: Error {}

    /// The player and the account around the picks, and what became of each.
    @MainActor
    private final class Listener {
        let picks = SourcePicks()
        var moment: SourcePicks.Moment
        var steps: [String: SourcePicks.Step] = [:]
        var failures: [String] = []
        var followed: [String] = []

        init(playing song: String?, isPlaying: Bool = true) {
            moment = SourcePicks.Moment(
                accountId: UUID(), songId: song, entryId: song == nil ? nil : UUID(), isPlaying: isPlaying)
        }

        func play(_ song: String) {
            moment.songId = song
            moment.entryId = UUID()
            moment.isPlaying = true
        }

        func pick(_ song: String, startsSong: Bool, _ save: SlowSave) -> Task<Void, Never> {
            picks.pick(
                for: song, startsSong: startsSong, now: { self.moment }, save: { try await save.answer() },
                failed: { self.failures.append(song) },
                saved: { step in
                    self.steps[song] = step
                    return { self.followed.append(song) }
                })
        }
    }

    @Test func thePlayingSongGoesOverAndAnotherOneStarts() async {
        let listener = Listener(playing: "playing")
        let first = SlowSave()
        let over = listener.pick("playing", startsSong: false, first)
        #expect(listener.picks.saving == "playing")
        first.finish()
        await over.value
        #expect(listener.steps["playing"] == .changeOver(resumes: false))
        #expect(listener.picks.saving == nil)

        let second = SlowSave()
        let start = listener.pick("held", startsSong: true, second)
        second.finish()
        await start.value
        #expect(listener.steps["held"] == .start)
    }

    /// The save of the song picked first was still on its way when another was picked: the phone kept its old copy, and
    /// played the old source under the new one's tick.
    @Test func aPickOvertakenByAnotherIsStillRemembered() async {
        let listener = Listener(playing: "playing")
        let (first, second) = (SlowSave(), SlowSave())
        let early = listener.pick("playing", startsSong: false, first)
        let late = listener.pick("held", startsSong: true, second)
        #expect(listener.picks.saving == "held")
        first.finish()
        await early.value
        #expect(listener.steps["playing"] == .remember)
        #expect(listener.picks.saving == "held")
        second.finish()
        await late.value
        #expect(listener.steps["held"] == .start)
        #expect(listener.picks.saving == nil)
        await Task.yield()
        #expect(!listener.followed.contains("playing"))
    }

    @Test func aSongStartedMeanwhileIsNotCutOff() async {
        let listener = Listener(playing: "playing")
        let save = SlowSave()
        let pick = listener.pick("held", startsSong: true, save)
        listener.play("another")
        save.finish()
        await pick.value
        #expect(listener.steps["held"] == .remember)
        #expect(listener.picks.saving == nil)
    }

    @Test func aPickEndsWithItsAccount() async {
        let listener = Listener(playing: "playing")
        let save = SlowSave()
        let pick = listener.pick("held", startsSong: true, save)
        listener.moment.accountId = UUID()
        save.finish()
        await pick.value
        #expect(listener.steps.isEmpty)
        #expect(listener.picks.saving == nil)

        let refused = SlowSave()
        let failing = listener.pick("held", startsSong: true, refused)
        listener.moment.accountId = nil
        refused.finish(.failure(Refused()))
        await failing.value
        #expect(listener.failures.isEmpty)
        #expect(listener.picks.saving == nil)
    }

    @Test func onlyTheLatestPickIsToldWhenItFails() async {
        let listener = Listener(playing: "playing")
        let (first, second) = (SlowSave(), SlowSave())
        let early = listener.pick("playing", startsSong: false, first)
        let late = listener.pick("held", startsSong: true, second)
        first.finish(.failure(Refused()))
        await early.value
        #expect(listener.failures.isEmpty && listener.picks.saving == "held")
        second.finish(.failure(Refused()))
        await late.value
        #expect(listener.failures == ["held"])
        #expect(listener.picks.saving == nil && listener.steps.isEmpty)
    }

    @Test func aPausedSongPlaysAfterAPickInItsMenuUnlessItWasPausedSince() async {
        let paused = Listener(playing: "song", isPlaying: false)
        let first = SlowSave()
        let pick = paused.pick("song", startsSong: true, first)
        first.finish()
        await pick.value
        #expect(paused.steps["song"] == .changeOver(resumes: true))

        let playing = Listener(playing: "song")
        let second = SlowSave()
        let other = playing.pick("song", startsSong: true, second)
        playing.moment.isPlaying = false
        second.finish()
        await other.value
        #expect(playing.steps["song"] == .changeOver(resumes: false))
    }
}
