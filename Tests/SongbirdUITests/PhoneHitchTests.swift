import XCTest

/// Stutter, measured by iOS itself on a test iPhone: `XCTHitchMetric` (Xcode 26) reports the hitch time ratio
/// (milliseconds late per second on screen), the number of hitches and the frame rate for each test. It reports
/// nothing in the simulator, so these only mean something on the phone: `scripts/phone-hitch-test.sh`.
///
/// Apple's own bar for the hitch time ratio: under 5 ms/s is good, 5 to 10 is noticed, over 10 is bad.
///
/// Two kinds of test:
/// - **Tour tests touch nothing.** They launch the app muted with one of its own debug tours (the same ones
///   `scripts/phone-hitch-test.sh` runs) and measure while it plays. They take over the screen like any launch, so the
///   phone must be out of the owner's hands, but no tap can land on a call.
/// - **Scroll tests make real touches** (swipes on a list). The rule of `PhoneTouchTests` holds: only with the owner's
///   word that no call, FaceTime or floating video is on screen. Their names start with `testScroll`.
///
/// Every run is three launches of the same thing; the script prints each value, and run-to-run noise on this app
/// has been up to ±50%, so compare medians of the same test on the same build before believing a change.
@MainActor
final class PhoneHitchTests: XCTestCase {
    private func note(_ text: String) {
        print("HITCHTEST \(text)")
    }

    private func options() -> XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        return options
    }

    /// Launches the app with a tour's flags and measures `seconds` of it, starting `lead` seconds after launch so
    /// the launch itself isn't counted.
    private func measureTour(_ flags: [String], lead: TimeInterval, seconds: TimeInterval) {
        let app = XCUIApplication()
        app.launchArguments = flags + ["-SongbirdDebugSilent"]
        measure(metrics: [XCTHitchMetric(application: app)], options: options()) {
            app.launch()
            Thread.sleep(forTimeInterval: lead)
            startMeasuring()
            Thread.sleep(forTimeInterval: seconds)
            stopMeasuring()
            app.terminate()
        }
    }

    /// Opens a page by its debug route and measures four fast swipes up and four back down.
    private func measureScroll(route: String, settle: TimeInterval = 8) {
        let app = XCUIApplication()
        app.launchArguments = ["-SongbirdDebugRoute", route, "-SongbirdDebugSilent"]
        measure(metrics: [XCTHitchMetric(application: app)], options: options()) {
            app.launch()
            Thread.sleep(forTimeInterval: settle)
            let list =
                app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.scrollViews.firstMatch
            // Something of the system's over the app takes the touch meant for it: nothing is touched unless the
            // app's own list can be.
            guard list.exists, list.isHittable else {
                note("stopped: no list to scroll on \(route), or it is covered")
                startMeasuring()
                stopMeasuring()
                app.terminate()
                return
            }
            startMeasuring()
            for _ in 0..<4 { list.swipeUp(velocity: .fast) }
            for _ in 0..<4 { list.swipeDown(velocity: .fast) }
            stopMeasuring()
            app.terminate()
        }
    }

    // MARK: Tours (no touches)

    /// Lyrics playing by themselves for twenty seconds: the screen that must hold 120 frames a second.
    func testLyricsPlaying() {
        measureTour(["-SongbirdDebugOpenLyrics", "-SongbirdDebugStartAt", "20"], lead: 8, seconds: 20)
    }

    /// Now Playing opened and closed eight times.
    func testOpenAndClosePlayer() {
        measureTour(["-SongbirdDebugTour", "-SongbirdDebugOpenClose"], lead: 5, seconds: 23)
    }

    /// Cover, lyrics and Up next traded three rounds, then the lyrics button pressed four times a second.
    func testModeSwitches() {
        measureTour(["-SongbirdDebugTour", "-SongbirdDebugModeCycle"], lead: 5, seconds: 36)
    }

    /// Up next pressed again and again, as a thumb does.
    func testUpNextPresses() {
        measureTour(["-SongbirdDebugTour", "-SongbirdDebugQueueSpam"], lead: 5, seconds: 40)
    }

    /// Skips: four in the lyrics, four on the cover, two back. Plays and skips real songs (muted).
    func testSkips() {
        measureTour(["-SongbirdDebugTour", "-SongbirdDebugSkips"], lead: 5, seconds: 26)
    }

    // MARK: Scrolling (real touches: only with the owner's word that no call is on screen)

    func testScrollSongs() { measureScroll(route: "songs") }
    func testScrollAlbums() { measureScroll(route: "albums") }
    func testScrollArtists() { measureScroll(route: "artists") }
    func testScrollHome() { measureScroll(route: "home") }
    func testScrollPlaylist() { measureScroll(route: "playlist-first", settle: 10) }
    func testScrollArtistPage() { measureScroll(route: "artist-first", settle: 10) }
    func testScrollSearchResults() { measureScroll(route: "search-results:love", settle: 12) }
}
