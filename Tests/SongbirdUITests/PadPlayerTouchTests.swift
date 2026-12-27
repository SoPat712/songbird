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

    /// An app can be a window on an iPad, which a pull from the top edge moves. Its green button makes it fill the
    /// screen again.
    private func fillScreen() {
        let screen = XCUIScreen.main.screenshot().image.size
        let whole = max(screen.width, screen.height)
        guard app.frame.width < whole - 1 else { return }
        note("the window is \(app.frame.size) of \(screen)")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: 31)).tap()
        sleep(1)
        keep("window buttons")
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for owner in [app, board] {
            for button in owner.buttons.allElementsBoundByIndex.prefix(60)
            where ["screen", "zoom", "maximi", "minimi"].contains(where: button.label.lowercased().contains) {
                note("  \(button.label) \(button.frame)")
            }
        }
        for owner in [app, board] {
            let fill = owner.buttons.matching(
                NSPredicate(format: "label CONTAINS[c] 'full screen' OR label CONTAINS[c] 'maximize'")
            ).firstMatch
            guard fill.exists else { continue }
            fill.tap()
            sleep(2)
            break
        }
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
        return found.filter { $0.label.hasPrefix("More actions") && $0.frame.width == 44 }
            .first { !bar.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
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
        for (name, distance) in [("song", 0.5), ("Lyrics", 0.5), ("Up Next", 0.5), ("song", 0.12)] {
            pull(from: cover, by: distance, speed: .fast, hold: 0)
            // Opened again while it is still closing.
            if distance > 0.2 { sleep(2) }
            openFromBar(name == "song" ? nil : name)
            note("\(name): open \(isOpen)")
            if button("Show Lyrics") != nil { press("Show Lyrics", expecting: "Show Up Next", in: name) }
            pressAll("reopened by \(name)")
        }
        app.terminate()
    }

    /// In both layouts and after the page was arranged.
    func testButtonsAfterArranging() {
        open()
        for layout in ["Under Cover", "Along the Bottom"] {
            if let more = moreActions() { tap(more) }
            sleep(1)
            let item = app.buttons["Arrange This Page"]
            guard item.waitForExistence(timeout: 3) else {
                note("\(layout): the page couldn't be arranged")
                keep("\(layout)-no-editor")
                return
            }
            item.tap()
            sleep(1)
            for choice in [layout, "Swap Sides", "Larger lyrics", "Smaller lyrics", "Swap Sides"] {
                note("\(layout): \(choice) \(button(choice) != nil)")
                if let choice = button(choice) { tap(choice) }
                usleep(500_000)
            }
            keep("\(layout)-editor")
            press("Done", expecting: "Show Up Next", in: layout)
            sleep(1)
            pressAll(layout)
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
