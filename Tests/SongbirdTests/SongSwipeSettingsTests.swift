import Foundation
import Testing

@MainActor
struct SongSwipeSettingsTests {
    /// Sides with one queue action, as the tests of moving and limits were written for.
    private let oneQueueAction = SongSwipeSettings(leading: [.playLast], trailing: [.addToLibrary, .download])

    /// Apple Music's sides by default: Play Last and Play Next on one, Add to Library and Download on the other.
    @Test func theQueueSideHoldsPlayLastAndPlayNextByDefault() {
        let settings = SongSwipeSettings.standard

        #expect(settings.leading == [.playLast, .playNext])
        #expect(settings.trailing == [.addToLibrary, .download])
        #expect(settings.unused == [.favorite, .addToPlaylist, .goToAlbum, .goToArtist, .startRadio, .songDetails])
        #expect(settings.side(of: .playNext) == .leading)
        #expect(settings.side(of: .download) == .trailing)
        #expect(settings.side(of: .favorite) == nil)
    }

    /// The saved names never change: a side saved with Play Last or Play Next reads back as it was.
    @Test func aSavedPlayNextOrPlayLastReadsBackAsItself() {
        #expect(SongSwipeAction.playLast.rawValue == "playLast")
        #expect(SongSwipeAction.playNext.rawValue == "playNext")
        withScratchDefaults { defaults in
            defaults.set(["playLast", "playNext"], forKey: SongSwipeSettings.leadingKey)
            #expect(SongSwipeSettings(defaults: defaults).leading == [.playLast, .playNext])

            defaults.set(["playNext", "favorite"], forKey: SongSwipeSettings.leadingKey)
            #expect(SongSwipeSettings(defaults: defaults).leading == [.playNext, .favorite])
        }
    }

    /// Two on each side at most: more makes the swipe too big.
    @Test func aSideHoldsAtMostTwo() {
        var settings = oneQueueAction

        #expect(settings.canAdd(to: .leading))
        let changed0 = settings.add(.favorite, to: .leading)
        #expect(changed0)
        #expect(settings.leading == [.playLast, .favorite])
        #expect(!settings.canAdd(to: .leading))
        let full = settings
        let changed1 = settings.add(.goToAlbum, to: .leading)
        #expect(!changed1)
        #expect(settings == full)
        settings.remove(.download)
        let changed2 = settings.add(.goToAlbum, to: .trailing)
        #expect(changed2)
        #expect(settings.trailing == [.addToLibrary, .goToAlbum])
        let changed3 = settings.add(.goToArtist, to: .trailing)
        #expect(!changed3)
        // A longer list shows its first two.
        let long = SongSwipeSettings(leading: [.songDetails, .playLast, .favorite], trailing: [])
        #expect(long.shown { _ in true }.leading == [.songDetails, .playLast])
    }

    @Test func aHiddenActionSurvivesAChangeOfTheOthers() {
        let noLibrary = { (action: SongSwipeAction) in action != .addToLibrary }
        var settings = SongSwipeSettings.standard
        #expect(settings.shown(where: noLibrary).trailing == [.download])

        // It isn't shown, so there is room for a second one, and it comes back in its place on a server that has it.
        settings.changeShown(where: noLibrary) { $0.add(.favorite, to: .trailing) }
        #expect(settings.shown(where: noLibrary).trailing == [.download, .favorite])
        #expect(settings.shown { _ in true }.trailing == [.addToLibrary, .download])

        settings.changeShown(where: noLibrary) { $0.move(.favorite, by: -1) }
        #expect(settings.trailing == [.addToLibrary, .favorite, .download])
        settings.changeShown(where: noLibrary) { $0.replace(.favorite, with: .songDetails) }
        #expect(settings.trailing == [.addToLibrary, .songDetails, .download])
        settings.changeShown(where: noLibrary) { $0.remove(.songDetails) }
        #expect(settings == .standard)

        // The only one left on its side: nothing is shown there, and it's still saved.
        settings.changeShown(where: noLibrary) { $0.remove(.download) }
        #expect(settings.shown(where: noLibrary).trailing.isEmpty)
        #expect(settings.trailing == [.addToLibrary])
    }

    @Test func aThirdActionThatIsntShownCanBeMovedToTheOtherSide() {
        var settings = SongSwipeSettings(leading: [.playLast], trailing: [.addToLibrary, .download, .favorite])

        settings.changeShown(where: { _ in true }) { $0.add(.favorite, to: .leading) }

        #expect(settings.leading == [.playLast, .favorite])
        #expect(settings.trailing == [.addToLibrary, .download])
    }

    @Test func noActionSitsOnBothSidesOrTwiceOnOne() {
        // The leading side keeps an action both lists name.
        let both = SongSwipeSettings(leading: [.favorite, .playLast, .favorite], trailing: [.playLast, .download])
        #expect(both.leading == [.favorite, .playLast])
        #expect(both.trailing == [.download])

        // Adding to the other side moves it there.
        var settings = SongSwipeSettings(leading: [.playLast, .favorite], trailing: [.download])
        let changed4 = settings.add(.favorite, to: .trailing)
        #expect(changed4)
        #expect(settings.leading == [.playLast])
        #expect(settings.trailing == [.download, .favorite])
        // Adding it where it already is changes nothing.
        let changed5 = settings.add(.favorite, to: .trailing)
        #expect(changed5)
        #expect(settings.trailing == [.download, .favorite])

        // A full side takes nothing from the other, and the other keeps what it had.
        let twoASide = SongSwipeSettings(leading: [.playLast, .favorite], trailing: [.addToLibrary, .download])
        var full = twoASide
        let changed6 = full.add(.download, to: .leading)
        #expect(!changed6)
        #expect(full == twoASide)
    }

    @Test func removingAnActionFreesItToBeAddedAgain() {
        var settings = oneQueueAction

        settings.remove(.playLast)
        #expect(settings.leading.isEmpty)
        #expect(settings.unused.contains(.playLast))
        // Removing what isn't there changes nothing.
        settings.remove(.playLast)
        settings.remove(.songDetails)
        #expect(settings.leading.isEmpty)
        #expect(settings.trailing == [.addToLibrary, .download])
        // It comes back at the end of the side it is added to.
        let changed7 = settings.add(.playLast, to: .leading)
        #expect(changed7)
        #expect(settings.leading == [.playLast])
        // A side can be emptied.
        settings.remove(.addToLibrary)
        settings.remove(.download)
        #expect(settings.trailing.isEmpty)
    }

    /// A full side should be changeable without deleting first.
    @Test func anActionCanBeSwappedForOneOnNeitherSide() {
        var settings = oneQueueAction

        let swapped = settings.replace(.addToLibrary, with: .favorite)
        #expect(swapped)
        #expect(settings.trailing == [.favorite, .download])
        // One already on a side, or swapped for one that isn't there, changes nothing.
        let taken = settings.replace(.favorite, with: .playLast)
        let missing = settings.replace(.songDetails, with: .goToAlbum)
        #expect(!taken && !missing)
        #expect(settings.leading == [.playLast])
        #expect(settings.trailing == [.favorite, .download])
    }

    @Test func movingReordersAnActionWithinItsSide() {
        var settings = oneQueueAction

        settings.move(.download, by: -1)
        #expect(settings.trailing == [.download, .addToLibrary])
        // A move stops at the ends.
        settings.move(.download, by: -5)
        #expect(settings.trailing == [.download, .addToLibrary])
        settings.move(.download, by: 1)
        #expect(settings.trailing == [.addToLibrary, .download])
        settings.move(.download, by: 3)
        #expect(settings.trailing == [.addToLibrary, .download])
        // The other side is untouched, and an action on neither side doesn't move.
        settings.move(.songDetails, by: 1)
        settings.move(.playLast, by: 1)
        #expect(settings == oneQueueAction)
    }

    @Test func aListDragMovesRowsTheWayOnMoveDescribesIt() {
        var settings = oneQueueAction

        // The first row dragged below the last.
        settings.move(on: .trailing, fromOffsets: IndexSet(integer: 0), toOffset: 2)
        #expect(settings.trailing == [.download, .addToLibrary])
        // The last row dragged to the top.
        settings.move(on: .trailing, fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(settings.trailing == [.addToLibrary, .download])
        // Dropped where it was, and offsets that name no row: nothing moves.
        settings.move(on: .trailing, fromOffsets: IndexSet(integer: 1), toOffset: 1)
        settings.move(on: .trailing, fromOffsets: IndexSet(integer: 9), toOffset: 0)
        #expect(settings == oneQueueAction)
    }

    @Test func savedSidesComeBackAndUnknownActionsAreDropped() {
        withScratchDefaults { defaults in
            // Nothing saved: the defaults.
            #expect(SongSwipeSettings(defaults: defaults) == .standard)

            // "shareSong" stands for an action a newer build saved.
            defaults.set(["download", "shareSong", "favorite"], forKey: SongSwipeSettings.leadingKey)
            defaults.set([String](), forKey: SongSwipeSettings.trailingKey)
            let read = SongSwipeSettings(defaults: defaults)
            #expect(read.leading == [.download, .favorite])
            // A side saved empty stays empty.
            #expect(read.trailing.isEmpty)

            // Only one side saved: the other gets its default, less what the saved side already holds.
            defaults.removeObject(forKey: SongSwipeSettings.trailingKey)
            #expect(SongSwipeSettings(defaults: defaults).trailing == [.addToLibrary])

            // Something that isn't a list of names counts as never saved.
            defaults.set("playLast", forKey: SongSwipeSettings.leadingKey)
            #expect(SongSwipeSettings(defaults: defaults) == .standard)
        }
    }

    @Test func savingWritesTheRawValuesUnderTheTwoKeys() {
        withScratchDefaults { defaults in
            var settings = oneQueueAction
            settings.add(.songDetails, to: .leading)
            settings.save(to: defaults)

            #expect(defaults.stringArray(forKey: "songSwipe.leading") == ["playLast", "songDetails"])
            #expect(defaults.stringArray(forKey: "songSwipe.trailing") == ["addToLibrary", "download"])
            #expect(SongSwipeSettings(defaults: defaults) == settings)
        }
    }

    @Test func theStoreSavesEachChangeAndReadsItBack() {
        withScratchDefaults { defaults in
            let store = SongSwipeSettingsStore(defaults: defaults)
            #expect(store.settings == .standard)
            // A change that changes nothing saves nothing.
            store.update(where: { _ in true }) { $0.move(.playLast, by: -1) }
            #expect(defaults.object(forKey: SongSwipeSettings.leadingKey) == nil)

            store.update(where: { _ in true }) { $0.remove(.playLast) }
            #expect(defaults.stringArray(forKey: SongSwipeSettings.leadingKey) == ["playNext"])
            #expect(SongSwipeSettingsStore(defaults: defaults).settings == store.settings)

            // A reset takes off what isn't shown as well.
            store.update(where: { $0 != .addToLibrary }) { $0.add(.favorite, to: .trailing) }
            store.reset()
            #expect(store.settings == .standard)
            #expect(SongSwipeSettings(defaults: defaults) == .standard)
        }
    }

    @Test func everyActionHasItsOwnNameAndGlyph() {
        #expect(Set(SongSwipeAction.allCases.map(\.title)).count == SongSwipeAction.allCases.count)
        #expect(Set(SongSwipeAction.allCases.map(\.symbol)).count == SongSwipeAction.allCases.count)
        #expect(SongSwipeAction.allCases.allSatisfy { !$0.title.isEmpty && !$0.symbol.isEmpty })
        // The app's favorite is a star, never a heart.
        #expect(SongSwipeAction.favorite.symbol == "star")
    }

    /// Runs `body` with a settings store of its own, and leaves nothing behind.
    private func withScratchDefaults(_ body: (UserDefaults) -> Void) {
        let name = "SongSwipeSettingsTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            Issue.record("Couldn't make a scratch settings store")
            return
        }
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }
}

/// Offsets and drags are measured toward the trailing edge: positive shows the leading side's pills.
struct SongRowSwipePolicyTests {
    /// A 400-point row with three pills on the leading side and one on the trailing side.
    private let row = SongRowSwipePolicy(rowWidth: 400, leadingCount: 3, trailingCount: 1)

    @Test func threePillsNarrowToFitAndOneKeepsAppleMusicsWidth() {
        #expect(isClose(row.pillWidth(.leading), 62))
        #expect(isClose(row.revealWidth(.leading), 214))
        #expect(row.pillWidth(.trailing) == SongRowSwipePolicy.maximumPillWidth)
        #expect(isClose(row.revealWidth(.trailing), 78))
        // On a narrow row the pills stop at the smallest size a thumb can hit.
        let narrow = SongRowSwipePolicy(rowWidth: 200, leadingCount: 3, trailingCount: 0)
        #expect(narrow.pillWidth(.leading) == SongRowSwipePolicy.minimumPillWidth)
        // A side with nothing takes no room.
        #expect(narrow.pillWidth(.trailing) == 0)
        #expect(narrow.revealWidth(.trailing) == 0)
    }

    @Test func theRowFollowsTheFingerAsFarAsItsOwnWidth() {
        #expect(row.offset(start: 0, translation: 120) == 120)
        #expect(row.offset(start: 0, translation: -80) == -80)
        // From open, back across the middle to the other side in one drag.
        #expect(row.offset(start: 214, translation: -300) == -86)
        #expect(row.offset(start: 0, translation: 900) == 400)
        #expect(row.offset(start: 0, translation: -900) == -400)
        #expect(row.offset(start: 0, translation: .nan) == 0)
        // Before the row is measured nothing slides.
        #expect(
            SongRowSwipePolicy(rowWidth: 0, leadingCount: 3, trailingCount: 1).offset(start: 0, translation: 50) == 0)
    }

    @Test func aSideWithNothingGivesALittleAndNoMore() {
        let trailingOnly = SongRowSwipePolicy(rowWidth: 400, leadingCount: 0, trailingCount: 2)

        let nudge = trailingOnly.offset(start: 0, translation: 40)
        #expect(nudge > 0 && nudge < 10)
        #expect(trailingOnly.offset(start: 0, translation: 300) == 16)
        #expect(trailingOnly.offset(start: 0, translation: -120) == -120)
        // Let go there, it closes.
        #expect(trailingOnly.rest(offset: 16, velocity: 0) == .closed)
    }

    @Test func lettingGoPastHalfThePillsLeavesThemOpen() {
        #expect(row.rest(offset: 100, velocity: 0) == .closed)
        #expect(row.rest(offset: 120, velocity: 0) == .open(.leading))
        #expect(row.rest(offset: -30, velocity: 0) == .closed)
        #expect(row.rest(offset: -60, velocity: 0) == .open(.trailing))
        #expect(row.rest(offset: 0, velocity: 0) == .closed)

        #expect(row.offset(at: .closed) == 0)
        #expect(isClose(row.offset(at: .open(.leading)), 214))
        #expect(isClose(row.offset(at: .open(.trailing)), -78))
        #expect(row.offset(at: .run(.leading)) == 0)
    }

    @Test func aFlickOpensOrClosesFromWhereverTheRowIs() {
        // Toward open, once the row has come a little way.
        #expect(row.rest(offset: 40, velocity: 900) == .open(.leading))
        #expect(row.rest(offset: 10, velocity: 900) == .closed)
        #expect(row.rest(offset: -30, velocity: -900) == .open(.trailing))
        // Back toward closed, even from fully open.
        #expect(row.rest(offset: 200, velocity: -900) == .closed)
        #expect(row.rest(offset: -90, velocity: 900) == .closed)
    }

    @Test func onlyALongSwipeRunsTheFirstAction() {
        // Three pills open at 214; the detent is 30 points past them.
        #expect(row.armed(at: 236) == nil)
        #expect(row.armed(at: 250) == .leading)
        #expect(row.rest(offset: 250, velocity: 0) == .run(.leading))
        // One pill: half the row.
        #expect(row.armed(at: -190) == nil)
        #expect(row.armed(at: -210) == .trailing)
        #expect(row.rest(offset: -210, velocity: 0) == .run(.trailing))
        // However fast, a flick short of the line only opens the row.
        #expect(row.rest(offset: 230, velocity: 4000) == .open(.leading))
        // Once armed, a little way back keeps it; further back lets go of it.
        #expect(row.armed(at: 236, wasArmed: true) == .leading)
        #expect(row.rest(offset: 236, velocity: 0, wasArmed: true) == .run(.leading))
        #expect(row.armed(at: 226, wasArmed: true) == nil)
    }

    @Test func aSideWhoseFirstActionCantRunHasNoLongSwipe() {
        var guarded = row
        guarded.leadingFullSwipe = false

        #expect(guarded.fullSwipeDistance(.leading) == nil)
        #expect(guarded.armed(at: 390) == nil)
        #expect(guarded.rest(offset: 390, velocity: 0) == .open(.leading))
        // The other side keeps its own.
        #expect(guarded.rest(offset: -390, velocity: 0) == .run(.trailing))
    }

    @Test func onlyAMostlySidewaysDragIsASwipe() {
        #expect(SongRowSwipePolicy.isSideways(translation: CGPoint(x: 12, y: 3), velocity: CGPoint(x: 300, y: 60)))
        #expect(SongRowSwipePolicy.isSideways(translation: CGPoint(x: -12, y: -3), velocity: CGPoint(x: -300, y: -90)))
        // Up, down and diagonal drags scroll the list.
        #expect(!SongRowSwipePolicy.isSideways(translation: CGPoint(x: 3, y: 12), velocity: CGPoint(x: 40, y: 400)))
        #expect(!SongRowSwipePolicy.isSideways(translation: CGPoint(x: 10, y: 9), velocity: CGPoint(x: 200, y: 180)))
        // Where the finger is heading counts, not how it got there.
        #expect(!SongRowSwipePolicy.isSideways(translation: CGPoint(x: 12, y: 2), velocity: CGPoint(x: 50, y: 300)))
        // Asked before there is a speed, the travel decides.
        #expect(SongRowSwipePolicy.isSideways(translation: CGPoint(x: -14, y: 2), velocity: .zero))
        #expect(!SongRowSwipePolicy.isSideways(translation: .zero, velocity: .zero))
    }

    @Test func aClosedRowFollowsOnlyTowardASideWithPills() {
        let trailingOnly = SongRowSwipePolicy(rowWidth: 400, leadingCount: 0, trailingCount: 2)

        // Nothing to show for a swipe to the right, so the page's swipe back keeps it.
        #expect(!trailingOnly.accepts(direction: 300, from: 0))
        #expect(trailingOnly.accepts(direction: -300, from: 0))
        // Open, it follows either way: further open, or closed.
        #expect(trailingOnly.accepts(direction: 300, from: -190))
        #expect(trailingOnly.accepts(direction: -300, from: -190))
        #expect(!trailingOnly.accepts(direction: 0, from: 0))
        #expect(row.accepts(direction: 300, from: 0))
    }

    private func isClose(_ value: CGFloat, _ expected: CGFloat) -> Bool {
        abs(value - expected) < 0.001
    }
}
