import XCTest

/// Real touches on a test iPhone, for what the simulator's touches don't reproduce (2026-11-22: pressing and
/// holding a song on Search's Songs played it, while the same hold opened the menu in every simulator run).
/// Run only when the owner has handed the phone over AND said no call is on: `scripts/phone-touch-test.sh <test>`. The
/// app is launched muted (`-SongbirdDebugSilent`), nothing in a menu is ever chosen, and the app is closed
/// afterwards.
///
/// A call's banner, its audio menu or a FaceTime picture-in-picture window lies over the app where these tests
/// can't see it (`isHittable` stays true), and a tap meant for Songbird goes into the call: both happened on
/// 2026-11-22. The check after the first tap stops a run that went astray, but only after that one tap.
@MainActor
final class PhoneTouchTests: XCTestCase {
    private func keep(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func note(_ text: String) {
        print("TOUCHTEST \(text)")
    }

    private func miniPlayer(_ app: XCUIApplication) -> String {
        let pause = app.buttons["Pause"].firstMatch.exists
        let play = app.buttons["Play"].firstMatch.exists
        return "pause button \(pause), play button \(play)"
    }

    /// Holds the first song on Search's Songs tab for `seconds`, and says whether its menu opened and whether
    /// anything started playing.
    private func holdFirstSong(query: String, seconds: TimeInterval, typed: Bool, rowContaining: String? = nil) {
        let app = XCUIApplication()
        app.launchArguments =
            typed
            ? ["-SongbirdDebugRoute", "search", "-SongbirdDebugSilent"]
            : ["-SongbirdDebugRoute", "search-results:\(query)", "-SongbirdDebugSilent"]
        app.launch()
        sleep(8)
        if typed {
            let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.searchFields.firstMatch
            note("field exists \(field.exists)")
            field.tap()
            sleep(1)
            field.typeText(query)
        }
        sleep(10)
        keep("1-results")
        let chip = app.buttons["Songs"].firstMatch
        note("songs chip exists \(chip.exists), can be tapped \(chip.exists && chip.isHittable)")
        // Something of the system's over the app (a call's banner and its menu) takes the touch
        // meant for the app: nothing is touched unless the app's own control can be.
        guard chip.exists, chip.isHittable else {
            note("stopped: the Songs chip is covered")
            app.terminate()
            return
        }
        chip.tap()
        sleep(5)
        keep("2-songs")
        // The All tab has a "See all" beside Songs; the Songs tab has none.
        guard !app.buttons["See all Songs"].firstMatch.exists else {
            note("stopped: the Songs tab did not open, so the tap went somewhere else")
            app.terminate()
            return
        }
        note("before: \(miniPlayer(app))")
        let rows =
            rowContaining.map {
                app.descendants(matching: .any).matching(
                    NSPredicate(format: "label CONTAINS[c] %@ AND label BEGINSWITH[c] %@", $0, query))
            } ?? app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH[c] %@", query + ","))
        note("rows found \(rows.count)")
        let row = rows.firstMatch
        guard row.exists, row.isHittable else {
            note("no row to hold, or it is covered")
            app.terminate()
            return
        }
        note("row: \(row.label) | type \(row.elementType.rawValue) | frame \(row.frame)")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).press(forDuration: seconds)
        sleep(1)
        keep("3-after-hold")
        let menuIsOpen = app.buttons["Add to Queue"].firstMatch.exists || app.buttons["Song Details…"].firstMatch.exists
        note("held \(seconds)s: menu open \(menuIsOpen); \(miniPlayer(app))")
        sleep(3)
        keep("4-three-seconds-later")
        note("three seconds later: \(miniPlayer(app))")
        app.terminate()
    }

    /// The row that was held: a favorited library song, first on the Songs tab.
    func testHoldOnTheLibrarySong() {
        holdFirstSong(query: "erase me", seconds: 1.3, typed: false, rowContaining: "Lizzy McAlpine")
    }

    func testShortHoldOnTheLibrarySong() {
        holdFirstSong(query: "erase me", seconds: 0.7, typed: false, rowContaining: "Lizzy McAlpine")
    }

    func testBriefHoldOnTheLibrarySong() {
        holdFirstSong(query: "erase me", seconds: 0.45, typed: false, rowContaining: "Lizzy McAlpine")
    }

    func testHoldOnASearchSong() {
        holdFirstSong(query: "erase me", seconds: 1.3, typed: false)
    }

    func testHoldOnATypedSearchSong() {
        holdFirstSong(query: "Erase me", seconds: 1.3, typed: true)
    }

    func testShortHoldOnASearchSong() {
        holdFirstSong(query: "erase me", seconds: 0.6, typed: false)
    }
}
