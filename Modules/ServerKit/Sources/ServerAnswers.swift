import Foundation
import Synchronization

/// When each server last answered a request, whatever the request was. A check that the server is there is only
/// worth sending when nothing else has heard from it lately: at launch, the app's own pages had already answered
/// that question four or five times over, and every 30 s while it stayed open the check went out again beside
/// songs, progress reports and pages that were answering all along. On a line far from the server each check costs
/// a connection and a round trip for nothing.
public final class ServerAnswers: Sendable {
    public static let shared = ServerAnswers()

    private let answers = Mutex<[String: ContinuousClock.Instant]>([:])

    public init() {}

    /// Notes an answer from the server at `url`. A 5xx doesn't count: a proxy in front of a server that is down
    /// answers that way.
    public func note(_ response: URLResponse?, at now: ContinuousClock.Instant = .now) {
        guard let http = response as? HTTPURLResponse, http.statusCode < 500,
            let url = http.url, let key = Self.key(for: url)
        else { return }
        answers.withLock { $0[key] = now }
    }

    /// Whether the server at `url` answered any request within `interval` of `now`.
    public func answered(_ url: URL, within interval: Duration, now: ContinuousClock.Instant = .now) -> Bool {
        guard let key = Self.key(for: url), let last = answers.withLock({ $0[key] }) else { return false }
        return last.duration(to: now) < interval
    }

    /// Forgets every answer: an address that changed, or a test that starts clean.
    public func reset() {
        answers.withLock { $0.removeAll() }
    }

    /// Scheme, host and port: two servers on one host answer for themselves.
    private static func key(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = TransportSecurityPolicy.host(for: url) else {
            return nil
        }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }
}
