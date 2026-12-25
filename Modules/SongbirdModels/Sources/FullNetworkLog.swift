#if DEBUG
import Darwin
import Foundation
import Synchronization

/// Opt-in request timings for a debug tour, including exact paths with credential query values removed.
public enum FullNetworkLog {
    /// Read once so disabled logging does no per-request defaults work.
    public static let isEnabled = UserDefaults.standard.bool(forKey: "SongbirdNetworkLogFull")

    /// The part of the app that requested a resource.
    public enum Source: String, Sendable {
        case api, image, stream, download, lyrics, events
        /// The first seconds of an upcoming song, fetched ahead (`StreamHeads`).
        case head
    }

    struct Transaction: Sendable {
        var request: URLRequest
        var status: Int?
        var bytes: Int64
        var start: Date
        var firstByte: Date?
        var end: Date?
        var reused: Bool
        var serverTiming: String?
        var source: Source
        var cached: Bool
        /// When the request went out: time before it is the app's own wait for a connection, plus any connect.
        var requestStart: Date? = nil
        var connectStart: Date? = nil
        var connectEnd: Date? = nil
    }

    private struct Server: Hashable, Sendable {
        let host: String
        let port: Int

        init?(_ url: URL) {
            guard let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
            self.host = host.hasSuffix(".") ? String(host.dropLast()) : host
            port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        }
    }

    private static let servers = Mutex<Set<Server>>([])
    private static let output = DispatchQueue(label: "me.joshpatra.songbird.full-network-log", qos: .utility)
    private static let screen: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-SongbirdDebugRoute"),
            arguments.indices.contains(index + 1), !arguments[index + 1].isEmpty
        else { return nil }
        return arguments[index + 1]
    }()
    private static let launchDate: Date = {
        // Static initialization can happen long after launch, so ask for this process's actual start time.
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let count = UInt32(name.count)
        guard sysctl(&name, count, &info, &size, nil, 0) == 0,
            info.kp_proc.p_un.__p_starttime.tv_sec > 0
        else { return .now }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }()

    /// Remembers a verified server origin for classifying subsequent requests and redirects.
    public static func registerServer(_ url: URL) {
        guard isEnabled, let server = Server(url) else { return }
        servers.withLock { _ = $0.insert(server) }
    }

    /// Records each transaction, including redirects, retries and URLSession cache hits.
    @discardableResult
    public static func record(_ metrics: URLSessionTaskMetrics, source: Source) -> Bool {
        guard isEnabled else { return false }
        for metric in metrics.transactionMetrics {
            let response = metric.response as? HTTPURLResponse
            emit(
                Transaction(
                    request: metric.request, status: response?.statusCode,
                    bytes: metric.countOfResponseBodyBytesReceived,
                    start: metric.fetchStartDate ?? metrics.taskInterval.start,
                    firstByte: metric.responseStartDate,
                    end: metric.responseEndDate ?? metrics.taskInterval.end,
                    reused: metric.isReusedConnection,
                    serverTiming: response?.value(forHTTPHeaderField: "Server-Timing"),
                    source: source, cached: metric.resourceFetchType == .localCache,
                    requestStart: metric.requestStartDate, connectStart: metric.connectStartDate,
                    connectEnd: metric.connectEndDate
                ))
        }
        return !metrics.transactionMetrics.isEmpty
    }

    /// Records a resource served locally without making a URLSession task.
    public static func recordCacheHit(url: URL, source: Source) {
        guard isEnabled else { return }
        let now = Date.now
        emit(
            Transaction(
                request: URLRequest(url: url), status: nil, bytes: 0, start: now,
                firstByte: now, end: now, reused: false, serverTiming: nil, source: source, cached: true
            ))
    }

    /// Covers a completed download when its session supplies no transaction metrics.
    public static func record(_ task: URLSessionTask, startedAt: ContinuousClock.Instant?, source: Source) {
        guard isEnabled, let request = task.currentRequest ?? task.originalRequest else { return }
        let end = Date.now
        let elapsed = startedAt?.duration(to: .now).components
        let duration = elapsed.map { Double($0.seconds) + Double($0.attoseconds) / 1e18 }
        let response = task.response as? HTTPURLResponse
        emit(
            Transaction(
                request: request, status: response?.statusCode, bytes: task.countOfBytesReceived,
                start: duration.map { end.addingTimeInterval(-$0) } ?? end,
                firstByte: nil, end: startedAt == nil ? nil : end, reused: false,
                serverTiming: response?.value(forHTTPHeaderField: "Server-Timing"), source: source, cached: false
            ))
    }

    private static func emit(_ transaction: Transaction) {
        output.async {
            let knownServers = servers.withLock { $0 }
            guard let line = makeLine(transaction, servers: knownServers, launchDate: launchDate, screen: screen) else {
                return
            }
            print(line)
            fflush(stdout)
        }
    }

    static func makeLine(_ transaction: Transaction, serverURLs: [URL], launchDate: Date, screen: String?) -> String? {
        makeLine(transaction, servers: Set(serverURLs.compactMap(Server.init)), launchDate: launchDate, screen: screen)
    }

    private static func makeLine(
        _ transaction: Transaction, servers: Set<Server>, launchDate: Date, screen: String?
    ) -> String? {
        let url = transaction.request.url
        let path = url.map(requestPath) ?? "/"
        let host: String
        if path.hasPrefix("/allstarr/") || url?.port == 5274 {
            host = "allstarr"
        } else if let url, let server = Server(url), servers.contains(server) {
            host = "jellyfin"
        } else {
            host = "other"
        }
        let source: Source
        let segments = url?.path(percentEncoded: false).lowercased().split(separator: "/") ?? []
        if transaction.source == .api, segments.contains("lyrics") {
            source = .lyrics
        } else if transaction.source == .api, let path = url?.path(percentEncoded: false),
            path.hasSuffix("/allstarr/v1/events") || path.hasSuffix("/allstarr/v2/events")
        {
            source = .events
        } else {
            source = transaction.source
        }
        let null = NSNull()
        func milliseconds(_ date: Date?) -> Any {
            guard let date else { return null }
            let value = max(0, date.timeIntervalSince(transaction.start) * 1_000)
            return value.isFinite ? value as Any : null
        }
        let object: [String: Any] = [
            "method": transaction.request.httpMethod ?? "GET", "path": path, "host": host,
            "status": transaction.status.map { $0 as Any } ?? null,
            "bytes": transaction.cached ? 0 : max(0, transaction.bytes),
            "ttfb_ms": transaction.cached ? 0 : milliseconds(transaction.firstByte),
            "request_ms": transaction.cached ? 0 : milliseconds(transaction.requestStart),
            "connect_ms": transaction.connectStart.flatMap { start in
                transaction.connectEnd.map { max(0, $0.timeIntervalSince(start) * 1_000) as Any }
            } ?? null,
            "total_ms": transaction.cached ? 0 : milliseconds(transaction.end),
            "start_ms": max(0, transaction.start.timeIntervalSince(launchDate) * 1_000),
            "reused": transaction.reused,
            "server_timing": transaction.serverTiming.map { $0 as Any } ?? null,
            "source": source.rawValue, "cached": transaction.cached,
            "screen": screen.map { $0 as Any } ?? null,
        ]
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
            let json = String(data: data, encoding: .utf8)
        else { return nil }
        return "NETFULL " + json
    }

    private static func requestPath(_ url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "/" }
        let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        guard let query = components.percentEncodedQuery else { return path }
        // Decode names only: rebuilding query items would change spaces, escapes, order and bare values.
        // `code` and `secret` are Quick Connect's: either one lets a device into an account while it lasts.
        let secrets: Set<String> = ["api_key", "apikey", "token", "x-emby-token", "code", "secret"]
        let redacted = query.split(separator: "&", omittingEmptySubsequences: false).map { item in
            let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = parts.first.map(String.init) ?? ""
            guard secrets.contains((name.removingPercentEncoding ?? name).lowercased()), parts.count == 2 else {
                return String(item)
            }
            return name + "=REDACTED"
        }
        return path + "?" + redacted.joined(separator: "&")
    }
}
#endif
