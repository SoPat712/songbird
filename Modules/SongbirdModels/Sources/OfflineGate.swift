import Foundation
import Synchronization

/// Keeps the app off the network while the listener's Offline mode is on.
///
/// Pages and loaders check Offline mode themselves, so they can show what is on the phone instead of an error. A
/// check forgotten somewhere would spend the listener's data without a sign, so every session the app makes also
/// asks here: while the gate is closed, a request ends at once as "not connected" and nothing is sent.
///
/// The gate goes by the current account's switch as it was last seen. Both are kept across launches, because the
/// switch itself is read from the database a moment after the first requests of a launch would go out.
///
/// Downloads use a background session, which takes no gate; the download engine holds them itself in Offline mode.
public enum OfflineGate {
    /// Whose switch counts and what each account's switch last said. Apart from the gate itself so the rule can be
    /// tested without closing the gate for everything else in the process.
    struct State: Sendable, Equatable {
        /// The current account. Nil while signed out, when nothing is refused.
        var account: UUID?
        /// Accounts whose Offline mode switch was on when last seen.
        var offlineAccounts: Set<UUID> = []
        /// Sign-in screens showing. While there is one, requests pass, so a server can still be added.
        var signIns = 0

        var isClosed: Bool {
            guard signIns == 0, let account else { return false }
            return offlineAccounts.contains(account)
        }

        /// Notes what an account's switch says; true when that changed what is kept.
        mutating func setOfflineMode(_ isOn: Bool, for account: UUID) -> Bool {
            guard offlineAccounts.contains(account) != isOn else { return false }
            if isOn {
                offlineAccounts.insert(account)
            } else {
                offlineAccounts.remove(account)
            }
            return true
        }
    }

    private static let accountKey = "offlineGate.account"
    private static let offlineAccountsKey = "offlineGate.offlineAccounts"

    private static let state = Mutex(
        State(
            account: UserDefaults.standard.string(forKey: accountKey).flatMap { UUID(uuidString: $0) },
            offlineAccounts: Set(
                (UserDefaults.standard.stringArray(forKey: offlineAccountsKey) ?? []).compactMap {
                    UUID(uuidString: $0)
                }
            )
        ))
    private static let installed = Mutex(false)

    /// Whether requests are refused right now.
    public static var isClosed: Bool { state.withLock { $0.isClosed } }

    /// Names the account whose switch the gate goes by: the current one, each time that changes.
    public static func follow(account: UUID?) {
        let changed = state.withLock { state -> Bool in
            guard state.account != account else { return false }
            state.account = account
            return true
        }
        if changed { UserDefaults.standard.set(account?.uuidString, forKey: accountKey) }
    }

    /// Notes what an account's Offline mode switch says: when its settings are read, and each time it is flipped.
    public static func setOfflineMode(_ isOn: Bool, for account: UUID) {
        let saved = state.withLock { state -> [String]? in
            guard state.setOfflineMode(isOn, for: account) else { return nil }
            return state.offlineAccounts.map(\.uuidString).sorted()
        }
        if let saved { UserDefaults.standard.set(saved, forKey: offlineAccountsKey) }
    }

    /// A sign-in screen came on screen. Adding a server is something the listener asks for, and it needs the
    /// network whatever the current account's switch says.
    public static func signInAppeared() {
        state.withLock { $0.signIns += 1 }
    }

    /// A sign-in screen left the screen.
    public static func signInDisappeared() {
        state.withLock { $0.signIns = max(0, $0.signIns - 1) }
    }

    /// Puts the gate in front of `URLSession.shared`. Sessions the app makes itself take it from
    /// `gatedByOfflineMode()`. Called once at launch; later calls do nothing.
    public static func install() {
        let first = installed.withLock { installed -> Bool in
            defer { installed = true }
            return !installed
        }
        if first { URLProtocol.registerClass(OfflineGateProtocol.self) }
    }
}

extension URLSessionConfiguration {
    /// A copy of this configuration whose session asks the gate before every request.
    public func gatedByOfflineMode() -> URLSessionConfiguration {
        let gated = (copy() as? URLSessionConfiguration) ?? self
        let gate = ObjectIdentifier(OfflineGateProtocol.self)
        let others = (gated.protocolClasses ?? []).filter { ObjectIdentifier($0) != gate }
        gated.protocolClasses = [OfflineGateProtocol.self] + others
        return gated
    }
}

/// Ends a request as "not connected" while the gate is closed. While it is open this claims nothing, so the system
/// loads every request as it always did.
final class OfflineGateProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        guard let scheme = request.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        return OfflineGate.isClosed
    }

    override class func canInit(with task: URLSessionTask) -> Bool {
        guard let request = task.currentRequest ?? task.originalRequest else { return false }
        return canInit(with: request)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var userInfo: [String: Any] = [:]
        if let url = request.url { userInfo[NSURLErrorFailingURLErrorKey] = url }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet, userInfo: userInfo))
    }

    override func stopLoading() {}
}
