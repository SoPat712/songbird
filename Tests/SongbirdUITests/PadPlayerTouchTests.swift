import XCTest

/// Real touches on every button of an iPad's player: as it opens, while it is arranged, after that, and after a pull
/// that was let go. The app is launched muted and leaves the saved arrangement alone (`-SongbirdDebugKeepLayout`).
/// Play On and AirPlay are left out, since they ask the system about devices nearby.
@MainActor
final class PadPlayerTouchTests: XCTestCase {
    private var app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private func note(_ text: String) { print("TOUCHTEST \(text)") }

    private func keep(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func open(_ arguments: [String] = []) {
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments =
            ["-SongbirdDebugRoute", "now-playing-lyrics", "-SongbirdDebugSilent", "-SongbirdDebugKeepLayout"]
            + arguments
        app.launch()
        note("player open \(button("Pause", "Play").waitForExistence(timeout: 25))")
        sleep(3)
    }

    /// The first button with one of these names, or one that begins with it.
    private func button(_ names: String...) -> XCUIElement {
        let matches = names.map { NSPredicate(format: "label BEGINSWITH %@", $0) }
        return app.buttons.matching(NSCompoundPredicate(orPredicateWithSubpredicates: matches)).firstMatch
    }

    /// Presses in the middle of a button, whatever lies over it, and says whether the page answered.
    @discardableResult
    private func press(_ name: String, expecting result: String, in stage: String) -> Bool {
        let target = button(name)
        guard target.exists else {
            note("\(stage): \(name) isn't there")
            return false
        }
        let hittable = target.isHittable
        target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let answered = button(result).waitForExistence(timeout: 3)
        note("\(stage): \(name) -> \(result) \(answered ? "OK" : "DEAD") (hittable \(hittable), \(target.frame))")
        if !answered { keep("\(stage)-\(name)-dead") }
        return answered
    }

    private func pressAll(_ stage: String) {
        press("Pause", expecting: "Play", in: stage)
        press("Play", expecting: "Pause", in: stage)
        press("Show Up Next", expecting: "Show Lyrics", in: stage)
        press("Show Lyrics", expecting: "Lyrics on", in: stage)
        press("Sleep timer", expecting: "Close", in: stage)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        sleep(1)
        press("Pause", expecting: "Play", in: stage)
        press("Play", expecting: "Pause", in: stage)
        keep(stage)
    }

    private func arrange() -> Bool {
        button("More actions").tap()
        let item = button("Arrange This Page")
        guard item.waitForExistence(timeout: 3) else { return false }
        item.tap()
        return button("Done").waitForExistence(timeout: 3)
    }

    func testButtonsInEveryLayout() {
        open()
        pressAll("opened")
        for layout in ["Side Panel", "Balanced", "Big Lyrics", "Clean Cover"] {
            guard arrange() else {
                note("\(layout): the page couldn't be arranged")
                keep("\(layout)-no-editor")
                continue
            }
            let choice = button(layout)
            choice.tap()
            sleep(1)
            note("\(layout): chosen \(choice.isSelected)")
            button("Swap Sides").tap()
            button("Larger lyrics").tap()
            button("Smaller lyrics").tap()
            button("Swap Sides").tap()
            sleep(1)
            keep("\(layout)-editor")
            press("Done", expecting: "More actions", in: layout)
            sleep(1)
            pressAll(layout)
        }
        app.terminate()
    }

    /// Slow pulls, held at their end so that pictures can be taken from outside, then let go or thrown.
    func testPullsDown() {
        open()
        for (name, start) in [
            ("cover", CGVector(dx: 0.2, dy: 0.3)), ("handle", CGVector(dx: 0.5, dy: 0.05)),
            ("lyrics side", CGVector(dx: 0.97, dy: 0.2)),
        ] {
            let from = app.coordinate(withNormalizedOffset: start)
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: start.dx, dy: start.dy + 0.12))
            note("\(name): short pull begins")
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: 120, thenHoldForDuration: 3)
            sleep(2)
            let isOpen = button("Show Up Next").exists
            note("\(name): after a short pull the player is \(isOpen ? "open" : "closed")")
            guard isOpen else {
                open()
                continue
            }
            press("Pause", expecting: "Play", in: "after \(name)")
            press("Play", expecting: "Pause", in: "after \(name)")
        }
        app.terminate()
    }
}
