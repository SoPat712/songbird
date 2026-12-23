import Foundation
import SongbirdModels
import Synchronization

/// Enforces HTTPS for remote servers, with consent scoped to an account's exact hosts.
public struct TransportSecurityPolicy: Hashable, Sendable {
    private let approvedHosts: Set<String>

    /// Requires HTTPS outside the local network unless these hosts were explicitly approved.
    public init(approvedInsecureHTTPHosts: [String] = []) {
        approvedHosts = Set(approvedInsecureHTTPHosts.map(Self.normalizedHost))
    }

    /// Restores only the explicit host approvals saved with this account.
    public init(account: Account) {
        self.init(approvedInsecureHTTPHosts: account.allowsInsecureHTTP ? account.insecureHTTPHosts : [])
    }

    /// Whether this address needs the remote HTTP warnings before connecting.
    public static func requiresInsecureHTTPApproval(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "http" && !url.isPrivateNetworkAddress
    }

    /// The canonical host used to scope consent, independent of port and path.
    public static func host(for url: URL) -> String? {
        guard let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        return normalizedHost(host)
    }

    /// Throws before a remote HTTP request can send credentials or other data without consent.
    public func validate(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
            let host = Self.host(for: url)
        else { throw URLError(.badURL) }
        guard Self.requiresInsecureHTTPApproval(url), !approvedHosts.contains(host) else { return }
        throw TransportSecurityError.insecureHTTP(host: host)
    }

    /// Sends a request while checking redirects against the same host permissions.
    ///
    /// `sending` learns whether the request went out, for one that must not be made twice when only its answer is lost.
    public func data(
        for request: URLRequest, session: URLSession = .api, sending: RequestSending? = nil
    ) async throws -> (Data, URLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        try validate(url)
        let delegate = TransportSecurityRedirectDelegate(policy: self, sending: sending)
        let result = try await session.data(for: request, delegate: delegate)
        ServerAnswers.shared.note(result.1)
        try delegate.validateRedirects()
        guard let finalURL = result.1.url else { throw URLError(.badURL) }
        try validate(finalURL)
        return result
    }

    /// Opens an event stream with the same initial, redirect and final URL checks as data requests.
    public func bytes(
        for request: URLRequest, session: URLSession = .api
    ) async throws -> (URLSession.AsyncBytes, URLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        try validate(url)
        let delegate = TransportSecurityRedirectDelegate(policy: self)
        let result = try await session.bytes(for: request, delegate: delegate)
        ServerAnswers.shared.note(result.1)
        do {
            try delegate.validateRedirects()
            guard let finalURL = result.1.url else { throw URLError(.badURL) }
            try validate(finalURL)
            return result
        } catch {
            result.0.task.cancel()
            throw error
        }
    }

    private static func normalizedHost(_ host: String) -> String {
        var value = host.lowercased()
        if value.hasPrefix("["), value.hasSuffix("]") {
            value = String(value.dropFirst().dropLast())
        }
        if value.hasSuffix(".") { value.removeLast() }
        return value
    }
}

/// Whether a request with a body left the phone. After a timeout it tells a server that was never reached from one that
/// may have what it was sent.
public final class RequestSending: Sendable {
    private let sent = Mutex(false)

    /// Creates a note for one request.
    public init() {}

    /// Whether all of the body went out.
    public var isSent: Bool { sent.withLock { $0 } }

    func finish() { sent.withLock { $0 = true } }
}

/// Stops redirects before they send a request to an unapproved remote HTTP host.
public final class TransportSecurityRedirectDelegate: NSObject, URLSessionTaskDelegate {
    private let policy: TransportSecurityPolicy
    private let sending: RequestSending?
    private let rejectedURL = Mutex<URL?>(nil)

    /// Shares the immutable permissions of the request's account or sign-in attempt.
    public init(policy: TransportSecurityPolicy, sending: RequestSending? = nil) {
        self.policy = policy
        self.sending = sending
    }

    /// Notes a body that has gone out whole.
    public func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        if totalBytesSent >= totalBytesExpectedToSend { sending?.finish() }
    }

    /// Applies the policy to every redirect before URLSession follows it. A redirect that leaves the host the
    /// request was made to goes on without any header the request carried: the account's `Authorization` and the
    /// listener's own headers were meant for the server alone, and a custom header can have any name, so none
    /// is assumed harmless.
    public func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let url = request.url else { return nil }
        do {
            try policy.validate(url)
        } catch {
            rejectedURL.withLock { $0 = url }
            return nil
        }
        let original = task.originalRequest
        let carried = Set((original?.allHTTPHeaderFields ?? [:]).keys).union((request.allHTTPHeaderFields ?? [:]).keys)
        return RedirectHeaders.request(request, from: original?.url, withholding: carried)
    }

    /// Reports a refused redirect even when URLSession returns the original 3xx response.
    public func validateRedirects() throws {
        if let url = rejectedURL.withLock({ $0 }) { try policy.validate(url) }
    }

    /// Lets through a server whose certificate the listener chose to trust, and leaves every other to iOS
    /// (`ServerTrust`). The API session's own delegate answers for its requests; this one answers for a request
    /// made on a session without a delegate, such as `URLSession.shared`, where iOS asks the request's delegate.
    public func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        ServerTrust.shared.answer(challenge, completionHandler: completionHandler)
    }

    #if DEBUG
    /// Records policy-controlled requests, including downloads made by the song prefetcher.
    public func urlSession(
        _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        if FullNetworkLog.isEnabled {
            if let url = task.originalRequest?.url { FullNetworkLog.registerServer(url) }
            NetworkLog.record(metrics, source: task is URLSessionDownloadTask ? .download : .api)
        } else {
            NetworkLog.record(metrics, source: .api)
        }
    }
    #endif
}

/// A remote server cannot receive unencrypted requests until its host has been approved.
public enum TransportSecurityError: LocalizedError, Equatable, Sendable {
    case insecureHTTP(host: String)

    public var errorDescription: String? {
        switch self {
        case .insecureHTTP(let host):
            "\(host) needs HTTPS. Only addresses on your home network work without it."
        }
    }
}

struct TransportSecureAuthentication: ServerAuthenticating {
    let auth: any ServerAuthenticating
    let policy: TransportSecurityPolicy

    func withCustomHeaders(_ headers: CustomHeaders) -> any ServerAuthenticating {
        TransportSecureAuthentication(auth: auth.withCustomHeaders(headers), policy: policy)
    }

    func publicUsers(at address: URL) async throws -> [PublicUser] {
        try policy.validate(address)
        return try await auth.publicUsers(at: address)
    }

    func signIn(at address: URL, username: String, password: String) async throws -> SignInResult {
        try policy.validate(address)
        return try await auth.signIn(at: address, username: username, password: password)
    }

    func isQuickConnectEnabled(at address: URL) async throws -> Bool {
        try policy.validate(address)
        return try await auth.isQuickConnectEnabled(at: address)
    }

    func startQuickConnect(at address: URL) async throws -> QuickConnectSession {
        try policy.validate(address)
        return try await auth.startQuickConnect(at: address)
    }

    func isQuickConnectApproved(at address: URL, secret: String) async throws -> Bool {
        try policy.validate(address)
        return try await auth.isQuickConnectApproved(at: address, secret: secret)
    }

    func finishQuickConnect(at address: URL, secret: String) async throws -> SignInResult {
        try policy.validate(address)
        return try await auth.finishQuickConnect(at: address, secret: secret)
    }
}
