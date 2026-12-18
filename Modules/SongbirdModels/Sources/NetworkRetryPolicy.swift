import Foundation

/// When a failed read is worth asking for again, and how long to wait first.
///
/// Phones drop connections as they move between Wi-Fi and cellular, a server or its proxy can close a pooled
/// connection just as it's reused, and a reverse proxy answers 502–504 while Jellyfin restarts. A second try a
/// moment later usually works, so the screen loads instead of showing an error. Only reads are retried: sending a
/// POST or DELETE twice could make the same change twice. Cancelled work and refused sign-ins are never retried,
/// and a retry never starts once the call has run past `window`, so a slow timeout isn't repeated.
public struct NetworkRetryPolicy: Hashable, Sendable {
    /// Tries in all, the first one included; one means no retries.
    public var maxAttempts: Int
    /// The pause before the first retry, in seconds.
    public var baseDelay: TimeInterval
    /// How many times longer each later pause is than the one before.
    public var growth: Double
    /// How far a pause may stray either way, as a fraction of it, so phones that failed together don't retry in step.
    public var jitter: Double
    /// The longest Retry-After honored, in seconds; a server asking for a longer wait has its answer passed on.
    public var maximumRetryAfter: TimeInterval
    /// No retry starts if the call would then have taken longer than this, in seconds.
    public var window: TimeInterval

    /// Creates a policy; the defaults are `standard`.
    public init(
        maxAttempts: Int = 3, baseDelay: TimeInterval = 0.4, growth: Double = 4, jitter: Double = 0.2,
        maximumRetryAfter: TimeInterval = 5, window: TimeInterval = 20
    ) {
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.growth = growth
        self.jitter = jitter
        self.maximumRetryAfter = maximumRetryAfter
        self.window = window
    }

    /// Three tries, about 0.4 s and then 1.6 s apart.
    public static let standard = NetworkRetryPolicy()
    /// A single try.
    public static let never = NetworkRetryPolicy(maxAttempts: 1)

    /// Whether a request with this method can be sent twice without doing anything twice.
    public static func isIdempotent(_ method: String) -> Bool {
        ["GET", "HEAD"].contains(method.uppercased())
    }

    /// Whether an error is a passing network problem rather than the request's own. A phone with no network
    /// at all isn't one: the app's offline handling takes over at once instead of waiting through retries.
    public static func isTransient(_ error: any Error) -> Bool {
        guard !(error is CancellationError), let error = error as? URLError else { return false }
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    /// Whether a status says the server is briefly busy or between restarts: 429, 502, 503 or 504.
    /// Refused sign-ins (401, 403) and the server's own errors (500) are answers, not passing trouble.
    public static func isTransient(status: Int) -> Bool {
        [429, 502, 503, 504].contains(status)
    }

    /// Seconds to wait from a Retry-After value, which is either a number of seconds or an HTTP date.
    public static func retryAfter(_ value: String?, now: Date = .now) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Int(value) { return seconds >= 0 ? TimeInterval(seconds) : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }

    /// The pause, in seconds, before another try once `attempt` tries have failed, or nil when none should follow.
    /// - Parameters:
    ///   - elapsed: Seconds the call has taken so far.
    ///   - retryAfter: The server's Retry-After in seconds, when it sent one; the pause is never shorter.
    ///   - random: A number from zero to one that places the pause within its jitter.
    public func delay(
        afterAttempt attempt: Int, elapsed: TimeInterval, retryAfter: TimeInterval? = nil, random: Double
    ) -> TimeInterval? {
        guard attempt >= 1, attempt < maxAttempts else { return nil }
        if let retryAfter, retryAfter > maximumRetryAfter { return nil }
        let backoff = baseDelay * pow(growth, Double(attempt - 1))
        let spread = 1 + jitter * (2 * min(1, max(0, random)) - 1)
        let pause = max(retryAfter ?? 0, max(0, backoff * spread))
        guard elapsed + pause <= window else { return nil }
        return pause
    }

    /// Sorts a URLSession answer: a busy status asks for another try, anything else is passed on.
    public static func outcome(_ data: Data, _ response: URLResponse) -> NetworkAttemptResult<(Data, URLResponse)> {
        guard let http = response as? HTTPURLResponse, isTransient(status: http.statusCode) else {
            return .answer((data, response))
        }
        return .busy((data, response), retryAfter: retryAfter(http.value(forHTTPHeaderField: "Retry-After")))
    }

    /// Runs `attempt` until it brings an answer to pass on, fails in a way another try can't fix, or runs out of
    /// tries. The last busy answer is passed on as it is, and the last error is thrown, so callers see exactly what
    /// a single try would have shown them.
    /// - Parameters:
    ///   - sleep: Waits the given seconds between tries; tests pass one that doesn't sleep.
    ///   - random: A number from zero to one for each pause's jitter.
    ///   - attempt: One try, given its number from one.
    public func run<Value: Sendable>(
        sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        random: @Sendable () -> Double = { Double.random(in: 0...1) },
        _ attempt: @Sendable (Int) async throws -> NetworkAttemptResult<Value>
    ) async throws -> Value {
        let start = ContinuousClock.now
        var tries = 0
        while true {
            tries += 1
            let pause: TimeInterval
            do {
                switch try await attempt(tries) {
                case .answer(let value):
                    return value
                case .busy(let value, let retryAfter):
                    guard !Task.isCancelled,
                        let next = delay(
                            afterAttempt: tries, elapsed: Self.seconds(since: start), retryAfter: retryAfter,
                            random: random()
                        )
                    else { return value }
                    pause = next
                }
            } catch {
                guard !Task.isCancelled, Self.isTransient(error),
                    let next = delay(
                        afterAttempt: tries, elapsed: Self.seconds(since: start), random: random()
                    )
                else { throw error }
                pause = next
            }
            // A cancelled sleep throws, so a caller that went away never sends another try.
            try await sleep(pause)
        }
    }

    private static func seconds(since start: ContinuousClock.Instant) -> TimeInterval {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }
}

/// What one try of a read brought back.
public enum NetworkAttemptResult<Value: Sendable>: Sendable {
    /// An answer to pass on as it is.
    case answer(Value)
    /// An answer whose status asks for another try, with the server's Retry-After in seconds when it sent one.
    /// It's passed on when no tries are left.
    case busy(Value, retryAfter: TimeInterval?)
}
