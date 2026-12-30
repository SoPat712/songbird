import Foundation
import SongbirdModels
import Testing

/// Which notice is on screen when several library adds run at once, and what a notice says about an add that ended
/// before it began.
struct AdditionNoticeBoardTests {
    private func working(_ id: String, _ step: AllstarrAdditionSteps.Step = .fetching) -> AllstarrAdditionUpdate {
        AllstarrAdditionUpdate(
            id: id, itemId: "ext-\(id)", state: .adding,
            steps: AllstarrAdditionSteps(title: id, step: step, unit: .song))
    }

    private func ended(
        _ id: String, _ state: AllstarrLibraryState.State, reason: String? = nil
    ) -> AllstarrAdditionUpdate {
        AllstarrAdditionUpdate(
            id: id, itemId: "ext-\(id)", state: state, libraryItemId: state == .added ? "library-\(id)" : nil,
            reason: reason, steps: AllstarrAdditionSteps(title: id, unit: .song))
    }

    @Test func aSecondAddIsShownAndTheFirstComesBackAfterIt() throws {
        var board = AdditionNoticeBoard()
        board.receive(working("A"))
        board.receive(working("B"))
        #expect(board.shown?.update.id == "B")
        // The first add's steps don't trade places with the second's at every word.
        board.receive(working("A", .tagging))
        #expect(board.shown?.update.id == "B")

        board.receive(ended("B", .added))
        let done = try #require(board.shown)
        #expect(done.notice.title == "B is in your library")
        board.leave(done)
        #expect(board.shown?.update == working("A", .tagging))
    }

    @Test func twoAddsThatEndTogetherAreBothSeen() throws {
        var board = AdditionNoticeBoard()
        let before = [working("A"), working("B")]
        board.follow(before, since: [])
        let after = [ended("A", .added), ended("B", .added)]
        board.follow(after, since: before)
        // The same news from a second screen changes nothing.
        board.follow(after, since: before)
        let first = try #require(board.shown)
        #expect(first.update == ended("A", .added))
        board.leave(first)
        let second = try #require(board.shown)
        #expect(second.update == ended("B", .added))
        board.leave(second)
        #expect(board.shown == nil)

        board.follow([working("C")], since: after)
        #expect(board.shown?.update == working("C"))
        board.follow([], since: [working("C")])
        #expect(board.shown == nil)
    }

    @Test func aResultIsSeenBeforeAnotherAddsWord() throws {
        var board = AdditionNoticeBoard()
        board.receive(ended("A", .added))
        let first = try #require(board.shown)
        board.receive(working("B"))
        board.receive(ended("C", .failed))
        #expect(board.shown == first)

        board.leave(first)
        #expect(board.shown?.update.id == "C")
        _ = board.tap()
        #expect(board.shown?.update.id == "B")
    }

    @Test func aResultThatCameUnderAProblemIsNotLost() {
        var board = AdditionNoticeBoard()
        board.receive(ended("A", .failed))
        board.receive(ended("B", .needsLook))
        board.receive(ended("C", .added))
        #expect(board.shown?.update.id == "A")
        _ = board.tap()
        #expect(board.shown?.update.id == "B")
        _ = board.tap()
        #expect(board.shown?.update.id == "C")
        _ = board.tap()
        #expect(board.shown == nil)
    }

    @Test func hearingAWordTwiceShowsItOnce() throws {
        var once = AdditionNoticeBoard()
        var twice = AdditionNoticeBoard()
        for update in [
            working("A"), working("B"), ended("A", .added), ended("C", .failed), working("B", .tagging),
            ended("B", .notAdded),
        ] {
            once.receive(update)
            twice.receive(update)
            twice.receive(update)
            #expect(once == twice)
        }
        let done = try #require(once.shown)
        once.leave(done)
        once.receive(done.update)
        #expect(once.shown?.update.id == "C")
    }

    @Test func puttingAwayAStepPutsAwayTheOtherAddsStepsToo() {
        var board = AdditionNoticeBoard()
        board.receive(working("A"))
        board.receive(working("B"))
        _ = board.tap()
        #expect(board.shown == nil)
        board.receive(ended("A", .added))
        #expect(board.shown?.update.id == "A")
    }

    @Test func aCancelledAddLeavesTheQueue() {
        var board = AdditionNoticeBoard()
        board.receive(working("A"))
        board.receive(working("B"))
        board.receive(ended("A", .notAdded))
        board.receive(ended("B", .notAdded))
        #expect(board.shown == nil)
    }

    @Test func aSongAlreadyInTheLibrarySaysSoUnlessItsAddJustPutItThere() {
        var board = AdditionNoticeBoard()
        board.receive(ended("A", .inLibrary))
        #expect(board.shown?.notice.kind == .done)
        #expect(board.shown?.notice.title == "A is already in your library")

        var added = AdditionNoticeBoard()
        added.receive(ended("A", .added))
        added.receive(ended("A", .inLibrary))
        #expect(added.shown?.notice.title == "A is in your library")
        _ = added.tap()
        added.receive(ended("A", .inLibrary))
        #expect(added.shown == nil)
    }

    @Test func aLibraryThatNeverShowsTheFileEndsTheAddOnce() throws {
        var scanning = ended("A", .added)
        scanning.libraryItemId = nil
        scanning.steps.step = .scanning
        var board = AdditionNoticeBoard()
        board.receive(scanning)
        #expect(board.shown?.notice.isResult == false)

        let end = try #require(scanning.endedUnseen)
        board.receive(end)
        let done = try #require(board.shown)
        #expect(done.notice.kind == .done && done.notice.title == "A was added")
        #expect(done.notice.detail == "Your library doesn't show it yet")
        board.leave(done)
        // Hearing the same again changes nothing, but that the library shows it after all is news.
        board.receive(end)
        #expect(board.shown == nil)
        board.receive(ended("A", .added))
        #expect(board.shown?.notice.title == "A is in your library")

        #expect(working("A").endedUnseen == nil && ended("A", .added).endedUnseen == nil && end.endedUnseen == nil)
    }

    @Test func aReasonThatIsACodeIsNeverShown() throws {
        let known = try #require(AdditionNotice(ended("A", .failed, reason: "noSource")))
        #expect(known.detail == "allstarr couldn't find this on any of your services.")
        let unknown = try #require(AdditionNotice(ended("A", .failed, reason: "unmatched")))
        #expect(unknown.detail == nil)
        let held = try #require(AdditionNotice(ended("A", .needsLook, reason: "unmatched")))
        #expect(held.detail == "It needs an OK in the dashboard")
        let sentence = try #require(AdditionNotice(ended("A", .failed, reason: "The folder is full.")))
        #expect(sentence.detail == "The folder is full.")
    }
}
