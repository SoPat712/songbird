import Foundation
import OSLog
import Synchronization

/// The app's own messages of one category, in the system log. Everything in a message can be read there: name songs by
/// their id, and leave out addresses, names and anything a listener typed or signed in with.
///
/// Test builds also hand each message to whoever keeps a copy (`keep`), at the moment it is logged. Reading the
/// messages back out of the system log instead, every ten seconds, kept a helper process of iOS at a third of a
/// processor core for as long as the app ran, and lost the last ones when iOS put the app to sleep.
public struct AppLog: Sendable {
    private let category: String
    private let logger: Logger

    public init(_ category: String) {
        self.category = category
        logger = Logger(subsystem: "me.joshpatra.songbird", category: category)
    }

    public func notice(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        Self.hand(message, of: category)
    }

    /// `hidden` is for what only a debugger may show, such as an error that can hold an address.
    public func error(_ message: String, hidden: String? = nil) {
        if let hidden {
            logger.error("\(message, privacy: .public) \(hidden, privacy: .private)")
        } else {
            logger.error("\(message, privacy: .public)")
        }
        Self.hand(message, of: category)
    }

    /// A number with a fixed count of digits after its point, the same in every language.
    public static func fixed(_ value: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", value) }

    #if DEBUG
    private static let keeper = Mutex<(@Sendable (_ category: String, _ message: String) -> Void)?>(nil)

    /// From now on every message also goes to `receive`, on the thread it was logged from.
    public static func keep(_ receive: @escaping @Sendable (_ category: String, _ message: String) -> Void) {
        keeper.withLock { $0 = receive }
    }

    private static func hand(_ message: String, of category: String) {
        keeper.withLock { $0 }?(category, message)
    }
    #else
    @inline(__always) private static func hand(_ message: String, of category: String) {}
    #endif
}
