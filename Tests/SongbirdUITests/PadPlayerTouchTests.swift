import AVFoundation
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

    // MARK: The pages around the player

    /// Presses the first button or sidebar row whose name starts so, and lists what is there instead when it's missing.
    @discardableResult
    private func go(_ name: String, exactly: Bool = false, in stage: String, rest: UInt32 = 2) -> Bool {
        let match = NSPredicate(format: exactly ? "label == %@" : "label BEGINSWITH %@", name)
        let found = [app.buttons, app.cells].map { $0.matching(match).firstMatch }
        for _ in 0..<12 where !found.contains(where: \.exists) { usleep(500_000) }
        guard let target = found.first(where: \.exists) else {
            note("\(stage): \(name) isn't there")
            for button in buttons().prefix(30) { note("  \(button.label.prefix(44)) \(button.frame.integral)") }
            keep("\(stage)-missing")
            return false
        }
        target.tap()
        sleep(rest)
        note("\(stage): pressed \(name)")
        return true
    }

    /// Takes a row out of the sidebar and brings it back.
    func testEditsTheSidebar() {
        launch("home")
        sleep(4)
        fillScreen()
        if !app.buttons["Edit"].exists { go("Show Sidebar", in: "sidebar") }
        keep("sidebar")
        for round in ["hides", "shows"] {
            guard go("Edit", in: round) else { break }
            keep("sidebar-\(round)-editing")
            for element in [app.switches, app.images, app.buttons, app.cells] {
                for row in element.matching(NSPredicate(format: "label CONTAINS 'Genres'")).allElementsBoundByIndex {
                    note("\(round): \(row.elementType.rawValue) \(row.label) \(row.value ?? "") \(row.frame.integral)")
                }
            }
            app.cells.matching(NSPredicate(format: "label CONTAINS 'Genres'")).firstMatch.tap()
            sleep(1)
            keep("sidebar-\(round)-changed")
            go("Done", in: round)
            keep("sidebar-\(round)")
        }
        app.terminate()
    }

    /// Makes a playlist from the sidebar, fills it from an album's songs, moves one and deletes it again.
    func testMakesAndEditsAPlaylist() {
        let name = "Touch Test \(Int(Date.now.timeIntervalSince1970) % 100_000)"
        launch("home")
        sleep(4)
        fillScreen()
        if !app.buttons["Edit"].exists { go("Show Sidebar", in: "playlist") }
        guard go("New Playlist", in: "playlist") else { return }
        keep("playlist-name")
        app.textFields.firstMatch.typeText(name)
        guard go("Create", in: "playlist", rest: 5) else { return }
        keep("playlist-empty")
        launch("album-first:0")
        sleep(4)
        // The songs' own menus: the album's has no such entry.
        let songs = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'More actions for '"))
            .allElementsBoundByIndex
            .filter { $0.frame.minY > 330 && $0.frame.maxY < app.frame.height - 110 }
        for (index, song) in songs.prefix(3).enumerated() {
            song.tap()
            sleep(1)
            guard go("Add to Playlist", in: "song \(index)", rest: 3) else { break }
            if index == 0 { keep("playlist-choosing") }
            guard go(name, in: "song \(index)", rest: 3) else { break }
        }
        keep("playlist-added")
        launch("playlists")
        sleep(5)
        guard go(name, in: "playlist", rest: 4) else { return note("LEFT BEHIND: \(name)") }
        keep("playlist-page")
        if go("More playlist actions", in: "playlist"), go("Edit Playlist", in: "playlist") {
            keep("playlist-editing")
            let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
            if handles.count > 2 {
                handles.element(boundBy: 2).press(
                    forDuration: 0.4, thenDragTo: handles.element(boundBy: 0), withVelocity: .slow,
                    thenHoldForDuration: 0.3)
                sleep(1)
                keep("playlist-moved")
            }
            go("Done", in: "playlist", rest: 4)
            keep("playlist-edited")
        }
        if go("More playlist actions", in: "playlist"), go("Delete Playlist", in: "playlist") {
            keep("playlist-deleting")
            go("Delete Playlist", in: "playlist", rest: 4)
        }
        keep("playlist-gone")
        launch("playlists")
        sleep(5)
        let left = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch.exists
        note(left ? "LEFT BEHIND" : "gone")
        app.terminate()
    }

    /// The small player stays at the window's foot while the keyboard is up, and the page still ends above both.
    func testSearchKeepsThePlayerAtTheFoot() {
        launch("search")
        sleep(5)
        fillScreen()
        keep("search-before")
        let field = [app.searchFields, app.textFields].map(\.firstMatch).first(where: \.exists)
        guard let field else { return note("no search field") }
        field.tap()
        sleep(2)
        keep("search-keyboard")
        field.typeText("love")
        sleep(5)
        keep("search-results")
        app.swipeUp()
        sleep(2)
        keep("search-scrolled")
        app.terminate()
    }

    /// Every hold on Autoplay has to bring songs that none of the lists before it had. The queue is kept first and put
    /// back, since the test route plays the first album; its last song leaves Autoplay's songs in sight.
    func testHoldsAutoplay() {
        queueFile("keep")
        launch("now-playing-queue")
        sleep(8)
        fillScreen()
        for line in tree() { note("  \(line)") }
        for _ in 0..<11 {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 369, dy: 691)).tap()
            usleep(500_000)
        }
        sleep(6)
        keep("autoplay-0")
        for hold in 1...4 {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 813, dy: 105))
                .press(forDuration: hold == 4 ? 0.7 : 1)
            sleep(4)
            keep("autoplay-\(hold)")
        }
        app.terminate()
        queueFile("restore")
    }

    private func queueFile(_ action: String) {
        app.launchArguments = ["-SongbirdDebugSilent", "-SongbirdDebugQueueFile", action]
        app.launch()
        sleep(6)
        app.terminate()
    }

    /// Everything on the page that has a name, as VoiceOver would find it.
    private func tree() -> [String] {
        var lines: [String] = []
        func look(_ element: any XCUIElementSnapshot) {
            if !element.label.isEmpty, !element.frame.isEmpty {
                lines.append("\(element.elementType.rawValue) \(element.label.prefix(50)) \(element.frame.integral)")
            }
            element.children.forEach(look)
        }
        do { look(try app.snapshot()) } catch { lines.append("can't be read: \(error.localizedDescription)") }
        return lines
    }

    /// An artist's songs, found by name: the magnifying glass on the artist's page, typing, and the list on its side and
    /// upright. Nothing is played.
    func testFindsAnArtistsSong() {
        launch("artist-first")
        sleep(6)
        fillScreen()
        keep("artist")
        let find = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Find a song by'")).firstMatch
        guard find.waitForExistence(timeout: 10) else { return note("no magnifying glass") }
        find.tap()
        sleep(3)
        keep("songs-keyboard")
        let field = [app.searchFields, app.textFields].map(\.firstMatch).first(where: \.exists)
        guard let field else { return note("no field to type in") }
        note("ready to type \(field.value(forKey: "hasKeyboardFocus") as? Bool ?? false)")
        field.typeText("a")
        sleep(4)
        keep("songs-found")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        keep("songs-found-upright")
        XCUIDevice.shared.orientation = .landscapeLeft
        app.terminate()
    }

    /// Opening the app must leave another app's music alone. The test plays silence as that other app; a song in Songbird,
    /// muted, shows that an interruption would be noticed. Only an app allowed to play in the background is told of one,
    /// and Xcode's test runner isn't: add `audio` to `UIBackgroundModes` in the built runner's Info.plist and sign it again.
    func testOpeningLeavesOtherMusicAlone() throws {
        queueFile("keep")
        let session = AVAudioSession.sharedInstance()
        var interruptions = 0
        var counted: [String: Int] = [:]
        let watch = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: nil
        ) { note in
            let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard kind == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { interruptions += 1 }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        silence.frameLength = 48_000
        let runner = XCUIApplication(bundleIdentifier: try XCTUnwrap(Bundle.main.bundleIdentifier))
        for route in ["home", "play-first-album"] {
            // Only the app in front may start to play.
            runner.activate()
            sleep(2)
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            try session.setCategory(.playback)
            try session.setActive(true)
            try engine.start()
            player.scheduleBuffer(silence, at: nil, options: .loops)
            player.play()
            sleep(2)
            interruptions = 0
            launch(route)
            for _ in 0..<12 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 1)) }
            note("\(route): interruptions \(interruptions), the other app still plays \(engine.isRunning)")
            counted[route] = interruptions
            app.terminate()
            engine.stop()
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        queueFile("restore")
        try XCTSkipIf(counted["play-first-album"] == 0, "The runner isn't told when another app takes the sound.")
        XCTAssertEqual(counted["home"], 0)
    }

    /// Opens the sheet that says which services' albums are the same one, and changes nothing there.
    func testOpensTheAlbumMatches() {
        launch("album-first:0")
        sleep(5)
        fillScreen()
        if go("Source", in: "matches"), go("Same Album?", in: "matches", rest: 6) { keep("matches-album") }
        app.terminate()
    }
}
