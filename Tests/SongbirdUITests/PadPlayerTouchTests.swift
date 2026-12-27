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

    private func open() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = [
            "-SongbirdDebugRoute", "now-playing-lyrics", "-SongbirdDebugSilent", "-SongbirdDebugKeepLayout",
        ]
        app.launch()
        note("player open \(app.buttons["Show Up Next"].waitForExistence(timeout: 25))")
        sleep(3)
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

    /// As it opens, after each kind of closing, and after a pull that was let go.
    func testButtonsAfterOpeningAndClosing() {
        open()
        pressAll("first")
        for (name, start) in [("cover", CGVector(dx: 0.2, dy: 0.3)), ("handle", CGVector(dx: 0.5, dy: 0.05))] {
            pull(from: start, by: 0.12, speed: 120, hold: 0.5)
            sleep(2)
            note("\(name): after a short pull the player is \(button("Show Up Next") == nil ? "closed" : "open")")
            if button("Show Up Next") != nil { pressAll("short pull, \(name)") }
            pull(from: start, by: 0.5, speed: .fast, hold: 0)
            sleep(2)
            let isClosed = button("Show Up Next") == nil
            note("\(name): after a long pull the player is \(isClosed ? "closed" : "open")")
            keep("long pull, \(name)")
            guard isClosed else { continue }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.935)).tap()
            sleep(2)
            note("\(name): opened again \(button("Show Up Next") != nil)")
            pressAll("reopened, \(name)")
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
