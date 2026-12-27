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

    private func launch(_ route: String) {
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = [
            "-SongbirdDebugRoute", route, "-SongbirdDebugSilent", "-SongbirdDebugKeepLayout",
        ]
        app.launch()
    }

    /// Opened by the test route, which plays the first album.
    private func open() {
        launch("now-playing-lyrics")
        note("player open \(app.buttons["Show Up Next"].waitForExistence(timeout: 25))")
        fillScreen()
        sleep(3)
    }

    /// An app can be a window on an iPad, which a pull from the top edge moves. The system's own buttons on it make it
    /// fill the screen again.
    private func fillScreen() {
        let screen = XCUIScreen.main.screenshot().image.size
        let whole = max(screen.width, screen.height)
        guard app.frame.width < whole - 1 else { return }
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let controls = board.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'window-controls'")).firstMatch
        guard controls.exists else { return note("the window has no buttons") }
        controls.tap()
        sleep(1)
        let shown = board.buttons.allElementsBoundByIndex.suffix(8)
        for button in shown { note("  \(button.label) \(button.identifier) \(button.frame)") }
        let fill = shown.first { button in
            ["full", "fill", "zoom", "maximi", "enter"].contains { word in
                button.label.lowercased().contains(word) || button.identifier.lowercased().contains(word)
            }
        }
        fill?.tap()
        sleep(2)
        note("the window is \(app.frame.size) of \(screen)")
    }

    private struct Found {
        let label: String
        let frame: CGRect
    }

    /// Every button there is, read in one go: asked one by one, a page behind the player took minutes.
    private func buttons() -> [Found] {
        var found: [Found] = []
        func look(_ element: any XCUIElementSnapshot) {
            if element.elementType == .button, !element.frame.isEmpty {
                found.append(Found(label: element.label, frame: element.frame))
            }
            element.children.forEach(look)
        }
        if let page = try? app.snapshot() { look(page) }
        return found
    }

    /// The player's own button of that name. The small player under it has some of the same names, with smaller buttons.
    private func button(_ name: String, in found: [Found]? = nil) -> Found? {
        (found ?? buttons()).filter { $0.label == name }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private func tap(_ button: Found) {
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: button.frame.midX, dy: button.frame.midY)).tap()
    }

    /// Presses in the middle of a button, whatever lies over it, and says whether the page answered with another one.
    @discardableResult
    private func press(_ name: String, expecting result: String, in stage: String) -> Bool {
        guard let target = button(name) else {
            note("\(stage): \(name) isn't there")
            return false
        }
        tap(target)
        var answered = false
        for _ in 0..<6 where !answered {
            usleep(200_000)
            answered = button(result) != nil
        }
        let place = "\(Int(target.frame.midX)) \(Int(target.frame.midY))"
        note("\(stage): \(name) -> \(result) \(answered ? "OK" : "DEAD") (\(place))")
        if !answered {
            keep("\(stage)-\(name)-dead")
            for button in buttons() { note("  \(button.label.prefix(40)) \(button.frame)") }
        }
        return answered
    }

    /// The song's menu in the player: under it the small player has one, and so has every row of the page.
    private func moreActions() -> Found? {
        let found = buttons()
        let bar = button("Show Now Playing", in: found)?.frame ?? .null
        return found.first { button in
            button.label.hasPrefix("More actions") && button.frame.width == 44
                && !bar.contains(CGPoint(x: button.frame.midX, y: button.frame.midY))
        }
    }

    private func pressAll(_ stage: String) {
        press("Pause", expecting: "Play", in: stage)
        press("Play", expecting: "Pause", in: stage)
        press("Show Up Next", expecting: "Show Lyrics", in: stage)
        press("Show Lyrics", expecting: "Show Up Next", in: stage)
        keep(stage)
    }

    private func pull(from start: CGVector, by distance: CGFloat, speed: XCUIGestureVelocity, hold: TimeInterval) {
        app.coordinate(withNormalizedOffset: start).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: start.dx, dy: start.dy + distance)),
            withVelocity: speed, thenHoldForDuration: hold)
    }

    private var isOpen: Bool { button("Show Up Next") != nil || button("Show Lyrics") != nil }

    /// Opens the player from the bar under the page: by the song itself, or by one of the bar's buttons.
    private func openFromBar(_ name: String?) {
        let found = buttons()
        guard let bar = button("Show Now Playing", in: found) else { return note("no bar") }
        let song = found.first { bar.frame.contains($0.frame) && $0.frame.width > 150 && $0.label != bar.label }
        guard let target = name.flatMap({ button($0, in: found) }) ?? song else { return note("no song in the bar") }
        tap(target)
        sleep(2)
    }

    func testFillsTheScreen() {
        launch("home")
        sleep(2)
        fillScreen()
        keep("window")
        app.terminate()
    }

    func testButtonsAfterAFreshStart() {
        launch("home")
        sleep(4)
        fillScreen()
        openFromBar(nil)
        note("open \(isOpen)")
        press("Play", expecting: "Pause", in: "fresh")
        pressAll("fresh")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        pressAll("turned upright")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        pressAll("turned back")
        app.terminate()
    }

    func testButtonsAfterClosing() {
        open()
        let cover = CGVector(dx: 0.2, dy: 0.3)
        for name in ["song", "Lyrics", "Up Next"] {
            pull(from: cover, by: 0.5, speed: .fast, hold: 0)
            sleep(2)
            openFromBar(name == "song" ? nil : name)
            note("\(name): open \(isOpen)")
            if button("Show Lyrics") != nil { press("Show Lyrics", expecting: "Show Up Next", in: name) }
            pressAll("reopened by \(name)")
        }
        app.terminate()
    }

    /// In both layouts, after the page was arranged from the song's menu and after a hold on the cover.
    func testButtonsAfterArranging() {
        open()
        for (layout, byHold) in [("Under Cover", false), ("Along the Bottom", true), ("Under Cover", true)] {
            let stage = "\(layout), \(byHold ? "hold" : "menu")"
            if byHold {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).press(forDuration: 1)
            } else if let more = moreActions() {
                tap(more)
                sleep(1)
                app.buttons["Arrange This Page"].tap()
            }
            sleep(1)
            for choice in [layout, "Swap Sides", "Larger lyrics", "Smaller lyrics", "Swap Sides"] {
                guard let choice = button(choice) else {
                    note("\(stage): \(choice) isn't there")
                    continue
                }
                tap(choice)
                usleep(300_000)
            }
            keep("\(stage)-editor")
            press("Done", expecting: "Show Up Next", in: stage)
            sleep(1)
            pressAll(stage)
        }
        app.terminate()
    }

    /// Changes the layout, closes the editor, and presses each button where it says it is and where it is drawn, should
    /// it still say where it was on the smaller page.
    func testButtonsAnswerWhereTheyAreDrawn() {
        open()
        for closing in ["Done", "a tap on the page"] {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).press(forDuration: 1)
            sleep(1)
            for choice in ["Along the Bottom", "Under Cover"] {
                if let choice = button(choice) { tap(choice) }
                usleep(600_000)
            }
            if closing == "Done", let done = button(closing) {
                tap(done)
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
            }
            sleep(2)
            note("\(closing): the editor is closed \(button("Done") == nil)")
            for (name, answer) in [("Pause", "Play"), ("Play", "Pause"), ("Show Up Next", "Show Lyrics")] {
                guard let said = button(name) else {
                    note("\(closing): \(name) isn't there")
                    continue
                }
                tap(said)
                sleep(1)
                let answers = button(answer) != nil
                note("\(closing): \(name) where it says \(said.frame.integral) \(answers ? "OK" : "DEAD")")
                if answers { continue }
                let shrunk = 0.874
                let x = (said.frame.midX - app.frame.width * (1 - shrunk) / 2) / shrunk
                let y = (said.frame.midY - 8) / shrunk
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)).tap()
                sleep(1)
                note("\(closing): \(name) at \(Int(x)) \(Int(y)) \(button(answer) == nil ? "DEAD" : "OK")")
            }
            keep(closing)
            if let lyrics = button("Show Lyrics") { tap(lyrics) }
            sleep(1)
        }
        app.terminate()
    }

    /// Slow pulls, held at their end so that pictures can be taken from outside.
    func testPullsDown() {
        open()
        for (name, start) in [("cover", CGVector(dx: 0.2, dy: 0.3)), ("handle", CGVector(dx: 0.5, dy: 0.05))] {
            note("\(name): slow pull begins")
            pull(from: start, by: 0.35, speed: 90, hold: 3)
            sleep(2)
            guard button("Show Up Next") == nil else { continue }
            open()
        }
        app.terminate()
    }
}
