import Foundation
import SongbirdModels
import Testing

/// The words of the notice about a library add, from what the server says at each step.
struct AdditionNoticeTests {
    private func update(
        _ state: AllstarrLibraryState.State, libraryItemId: String? = nil, reason: String? = nil,
        steps: AllstarrAdditionSteps
    ) -> AllstarrAdditionUpdate {
        AllstarrAdditionUpdate(
            id: "a1", itemId: "ext-1", state: state, libraryItemId: libraryItemId, reason: reason, steps: steps)
    }

    @Test func anAddOnItsWaySaysItsStepAndHowFarAlong() throws {
        let notice = try #require(
            AdditionNotice(
                update(
                    .adding,
                    steps: AllstarrAdditionSteps(
                        title: "Glown Up", step: .checking, stepsDone: 1, stepsTotal: 8, unit: .song
                    ))))
        #expect(notice.title == "Adding Glown Up")
        #expect(notice.detail == "Checking the quality · step 2 of 8")
        #expect(notice.kind == .working(progress: 0.125))
    }

    @Test func aFinishedAddWaitsForTheLibraryToShowIt() throws {
        let waiting = try #require(
            AdditionNotice(
                update(
                    .added,
                    steps: AllstarrAdditionSteps(
                        title: "Glown Up", step: .scanning, stepsDone: 7, stepsTotal: 8
                    ))))
        #expect(waiting.title == "Adding Glown Up")
        #expect(waiting.detail == "Waiting for your library to show it")

        let done = try #require(
            AdditionNotice(update(.added, libraryItemId: "jf-1", steps: AllstarrAdditionSteps(title: "Glown Up"))))
        #expect(done.kind == .done)
        #expect(done.title == "Glown Up is in your library")
        #expect(done.detail == nil)
    }

    @Test func aHeldAddSaysNothingWasAddedAndWhy() throws {
        let held = try #require(
            AdditionNotice(
                update(
                    .needsLook, reason: "The audio looks upsampled; nothing was added.",
                    steps: AllstarrAdditionSteps(title: "Glown Up", heldAt: .checking)
                )))
        #expect(held.kind == .problem)
        #expect(held.title == "Glown Up wasn't added")
        #expect(held.detail == "The audio looks upsampled; nothing was added.")

        let silent = try #require(AdditionNotice(update(.needsLook, steps: AllstarrAdditionSteps(title: "Glown Up"))))
        #expect(silent.detail == "It needs an OK in the dashboard")
    }

    @Test func anAddPastTheAllowanceSaysItStartsLater() throws {
        let later = try #require(
            AdditionNotice(update(.waitingForAllowance, steps: AllstarrAdditionSteps(title: "Glown Up"))))
        #expect(later.kind == .done)
        #expect(later.title == "Glown Up will be added later")
        #expect(later.detail == "It starts by itself when your add allowance frees up")
        let dated = try #require(
            AdditionNotice(
                update(
                    .waitingForAllowance, reason: "Your allowance frees up on Thursday.",
                    steps: AllstarrAdditionSteps(title: "Glown Up")
                )))
        #expect(dated.detail == "Your allowance frees up on Thursday.")
    }

    @Test func anAddWaitingItsDownloadTurnSaysWhenItStarts() throws {
        let now = Date(timeIntervalSince1970: 1_796_700_000)
        let soon = now.addingTimeInterval(20 * 60)
        let waiting = try #require(
            AdditionNotice(
                update(
                    .adding,
                    steps: AllstarrAdditionSteps(
                        title: "Glown Up", step: .fetching, stepsDone: 0, stepsTotal: 8, waitingUntil: soon
                    )), now: now))
        #expect(waiting.title == "Adding Glown Up")
        #expect(waiting.detail?.hasPrefix("Waiting its turn to download · starts ") == true)
        // The server's own words say whose turn it waits for.
        let named = try #require(
            AdditionNotice(
                update(
                    .adding, reason: "Waiting for Deezer's next turn.",
                    steps: AllstarrAdditionSteps(
                        title: "Glown Up", step: .fetching, waitingUntil: soon
                    )), now: now))
        #expect(named.detail == "Waiting for Deezer's next turn.")
        // Once the turn has come, the step is told as before.
        let started = try #require(
            AdditionNotice(
                update(
                    .adding,
                    steps: AllstarrAdditionSteps(
                        title: "Glown Up", step: .fetching, stepsDone: 0, stepsTotal: 8,
                        waitingUntil: now.addingTimeInterval(-5)
                    )), now: now))
        #expect(started.detail?.hasPrefix("Getting the music") == true)
    }

    @Test func anAlbumSaysHowManyOfItsSongsAreIn() throws {
        let working = try #require(
            AdditionNotice(
                update(
                    .adding,
                    steps: AllstarrAdditionSteps(
                        title: "Paper Moons", step: .tagging, stepsDone: 30, stepsTotal: 96, itemsDone: 3,
                        itemsTotal: 12, unit: .album
                    ))))
        #expect(working.detail == "Writing its tags · 3 of 12 songs")

        let part = try #require(
            AdditionNotice(
                update(
                    .needsLook, libraryItemId: "jf-album",
                    steps: AllstarrAdditionSteps(
                        title: "Paper Moons", itemsDone: 9, itemsTotal: 12, unit: .album
                    ))))
        #expect(part.title == "Part of Paper Moons was added")
        #expect(part.detail == "9 of 12 songs are in your library")
    }

    @Test func aCancelledAddHasNoNoticeAndANamelessOneStillReads() throws {
        #expect(AdditionNotice(update(.notAdded, steps: AllstarrAdditionSteps(title: "Glown Up"))) == nil)
        let nameless = try #require(
            AdditionNotice(update(.failed, reason: "No source had it.", steps: AllstarrAdditionSteps(unit: .album))))
        #expect(nameless.title == "The album couldn't be added")
    }

    @Test func aTappedNoticeComesBackAtTheNextStep() {
        func step(_ step: AllstarrAdditionSteps.Step, _ done: Int) -> AllstarrAdditionUpdate {
            update(
                .adding,
                steps: AllstarrAdditionSteps(title: "Check", step: step, stepsDone: done, stepsTotal: 7, unit: .song))
        }
        var board = AdditionNoticeBoard()
        board.receive(step(.checking, 2))
        #expect(board.shown?.notice.detail == "Checking the quality · step 3 of 7")

        let tapped = board.tap()
        #expect(tapped?.notice.detail == "Checking the quality · step 3 of 7")
        #expect(board.shown == nil)
        // The same step said again isn't news; the next one is, and so is the result.
        board.receive(step(.checking, 2))
        #expect(board.shown == nil)
        board.receive(step(.lyrics, 3))
        #expect(board.shown?.notice.detail == "Getting the lyrics · step 4 of 7")

        _ = board.tap()
        board.receive(update(.added, libraryItemId: "jf-1", steps: AllstarrAdditionSteps(title: "Check")))
        #expect(board.shown?.notice.title == "Check is in your library")
    }

    @Test func aProblemStaysUntilTappedAndATimedNoticeLeavesAlone() throws {
        var board = AdditionNoticeBoard()
        board.receive(update(.needsLook, reason: "Nothing was added.", steps: AllstarrAdditionSteps(title: "Glown Up")))
        let problem = try #require(board.shown)
        // Another add's steps don't push a problem aside.
        board.receive(
            AllstarrAdditionUpdate(
                id: "a2", itemId: "ext-2", state: .adding, libraryItemId: nil, reason: nil,
                steps: AllstarrAdditionSteps(title: "Check", step: .fetching, stepsDone: 0, stepsTotal: 7)
            ))
        #expect(board.shown == problem)

        _ = board.tap()
        board.receive(
            AllstarrAdditionUpdate(
                id: "a2", itemId: "ext-2", state: .adding, libraryItemId: nil, reason: nil,
                steps: AllstarrAdditionSteps(title: "Check", step: .checking, stepsDone: 1, stepsTotal: 7)
            ))
        let working = try #require(board.shown)
        #expect(working.notice.title == "Adding Check")
        // A timer set for the notice before doesn't take this one down.
        board.leave(problem)
        #expect(board.shown == working)
        board.leave(working)
        #expect(board.shown == nil)
    }
}
