import XCTest

/// Apple's own accessibility audit on Songbird's pages: elements VoiceOver can't name, targets too small to touch,
/// text that is cut or doesn't grow with the text size, and weak contrast. It touches nothing.
///
/// The pages come from `SONGBIRD_AUDIT_ROUTES` (debug routes, separated by commas); `fixture-*` routes need no server,
/// the others use the account the app is signed in to. `scripts/accessibility-audit.sh` runs it in the simulator.
/// The audit reads pixels for contrast, so text over a cover, a gradient or glass can be reported wrongly: look at the
/// screen before believing a contrast issue.
@MainActor
final class AccessibilityAuditTests: XCTestCase {
    private static let fixtures = [
        "fixture-home", "fixture-for-you", "fixture-downloads", "fixture-scrobbling", "fixture-equalizer",
        "fixture-listening", "fixture-made-for-you", "fixture-on-device-many", "fixture-queue",
    ]

    func testPages() throws {
        continueAfterFailure = true
        let asked = ProcessInfo.processInfo.environment["SONGBIRD_AUDIT_ROUTES"] ?? ""
        let routes = asked.isEmpty ? Self.fixtures : asked.split(separator: ",").map(String.init)
        var count = 0
        for route in routes {
            let app = XCUIApplication()
            app.launchArguments = ["-SongbirdDebugRoute", route, "-SongbirdDebugSilent"]
            app.launch()
            Thread.sleep(forTimeInterval: 4)
            var found = 0
            try app.performAccessibilityAudit { issue in
                found += 1
                // Read at once: the element is gone once the app closes.
                let element = issue.element.map { element in
                    let frame = element.frame
                    let place = "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
                    return "\(element.elementType.rawValue) \"\(element.label)\" at \(place)"
                }
                print("AUDIT \(route) | \(issue.compactDescription) | \(element ?? "no element")")
                return true
            }
            print("AUDIT \(route) | \(found) issues")
            count += found
            app.terminate()
        }
        XCTAssertEqual(count, 0, "The audit's findings are in the lines starting with AUDIT.")
    }
}
