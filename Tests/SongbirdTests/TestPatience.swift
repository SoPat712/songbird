import Foundation
import Testing

/// How long one test may take.
///
/// A minute by itself. The whole suite runs under the CPU guard on a shared Mac, and the guard stops the test
/// process outright whenever the machine is busy, so a test that needs two seconds of work can be in the middle
/// of it for minutes of the clock: those runs failed tests that were fine (the karaoke ones first).
/// `scripts/test-mac.sh` says how patient to be with `TEST_RUNNER_SONGBIRD_TEST_MINUTES` (xcodebuild hands the
/// test process the name without its prefix); a run from Xcode keeps the minute.
enum TestPatience {
    static let minutes: Int = {
        let asked = ProcessInfo.processInfo.environment["SONGBIRD_TEST_MINUTES"].flatMap { Int($0) } ?? 1
        return max(1, min(asked, 60))
    }()

    /// How long a test waits for something that comes within moments when nothing holds the process up: ten seconds
    /// for each minute it may take. With a fixed ten, a run held up for longer gave up the moment it went on.
    static let wait = Duration.seconds(10 * minutes)
}

extension Trait where Self == TimeLimitTrait {
    /// The time limit of every suite that has one: `TestPatience.minutes`.
    static var patientLimit: Self { .timeLimit(.minutes(TestPatience.minutes)) }
}
