#if DEBUG
import SongbirdModels
import Foundation
import HTTPTypes
import OpenAPIRuntime
import os

/// Opt-in diagnostics containing only route names, safe paging values and timing.
public enum NetworkLog {
    private static let logger = Logger(subsystem: "me.joshpatra.songbird", category: "network")
    private static let troubleLog = AppLog("network")

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "SongbirdNetworkLog") }

    /// Requests at least this slow, and failed ones, are logged on every test build: they are what a slow page was
    /// waiting for, and nobody has the full log on when it happens.
    private static let slow: TimeInterval = 1

    // Route templates prevent user names, item identifiers and custom server prefixes from
    // becoming log text. Unrecognized routes are withheld in full.
    private static let routes = [
        "/allstarr/v1/session", "/allstarr/v1/events", "/allstarr/v1/batch", "/allstarr/v1/tracks",
        "/allstarr/v1/tracks/facts", "/allstarr/v1/tracks/{id}", "/allstarr/v1/tracks/{id}/autoplay",
        "/allstarr/v1/tracks/{id}/lyrics", "/allstarr/v1/tracks/{id}/lyrics/sources",
        "/allstarr/v1/tracks/{id}/lyrics/source", "/allstarr/v1/tracks/{id}/match",
        "/allstarr/v1/tracks/{id}/match/reject", "/allstarr/v1/artists/{id}/follow",
        "/allstarr/v1/mixes", "/allstarr/v1/mixes/{id}/rows", "/allstarr/v1/mixes/{id}/cover",
        "/allstarr/v1/playback/resolve", "/allstarr/v1/playback/{id}", "/allstarr/v1/providers/{id}/icon",
        "/allstarr/v1/releases",
        "/allstarr/v1/reports", "/allstarr/v1/me/preferences", "/allstarr/v1/search/lyrics/services",
        "/allstarr/v1/search/lyrics", "/allstarr/v1/search", "/allstarr/v1/library/additions",
        "/allstarr/v1/artists/{id}/links", "/allstarr/v1/albums/{id}/links",
        "/Artists/AlbumArtists", "/Artists", "/Artists/{id}",
        "/Audio/{id}/stream", "/Audio/{id}/stream.mp3", "/Audio/{id}/Lyrics",
        "/DisplayPreferences/{id}", "/Items", "/Items/{id}",
        "/Items/{id}/InstantMix", "/Items/{id}/Similar", "/Items/{id}/Images/Primary",
        "/Playlists", "/Playlists/{id}/Items", "/Playlists/{id}/Items/{id}/Move/{id}",
        "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped",
        "/System/Info/Public",
        "/Users/Me", "/Users/Public", "/Users/AuthenticateByName",
        "/Users/AuthenticateWithQuickConnect", "/Users/{id}", "/Users/{id}/Items",
        "/UserFavoriteItems/{id}",
    ].map { $0.split(separator: "/").map(String.init) }.sorted { left, right in
        if left.count != right.count { return left.count > right.count }
        return left.filter { $0 != "{id}" }.count > right.filter { $0 != "{id}" }.count
    }

    private static let itemTypes: Set<String> = [
        "Audio", "AudioBook", "Folder", "MusicAlbum", "MusicArtist", "MusicGenre", "Playlist",
    ]
    private static let sortFields: Set<String> = [
        "Default", "Album", "AlbumArtist", "Artist", "DateCreated", "DatePlayed", "PremiereDate",
        "SortName", "Name", "Random", "Runtime", "ProductionYear", "PlayCount", "IsFolder",
        "IsUnplayed", "IsPlayed", "DateLastContentAdded", "ParentIndexNumber", "IndexNumber",
    ]

    /// A pure projection: no authority, fragment, dynamic path values or sensitive queries survive.
    static func redactedPath(_ rawPath: String?) -> String {
        guard let rawPath, let components = URLComponents(string: rawPath) else { return "/[redacted]" }
        let segments = components.percentEncodedPath.split(separator: "/").map {
            String($0).removingPercentEncoding ?? ""
        }
        var path = "/[redacted]"
        for route in routes where segments.count >= route.count {
            let suffix = segments.suffix(route.count)
            guard
                zip(route, suffix).allSatisfy({ template, segment in
                    template == "{id}" || template == segment
                })
            else { continue }
            let prefix = segments.count == route.count ? "" : "/[redacted]"
            path = prefix + "/" + route.map { $0 == "{id}" ? "[redacted]" : $0 }.joined(separator: "/")
            break
        }
        let query = (components.queryItems ?? []).compactMap { item -> String? in
            guard let value = item.value else { return nil }
            let valid: Bool
            let name: String
            switch item.name.lowercased() {
            case "startindex", "limit":
                name = item.name.lowercased() == "startindex" ? "StartIndex" : "Limit"
                valid = !value.isEmpty && value.count <= 10 && value.utf8.allSatisfy { (48...57).contains($0) }
            case "includeitemtypes":
                name = "IncludeItemTypes"
                valid = safeList(value, values: itemTypes)
            case "sortby":
                name = "SortBy"
                valid = safeList(value, values: sortFields)
            default:
                return nil
            }
            return name + "=" + (valid ? value : "[redacted]")
        }
        return query.isEmpty ? path : path + "?" + query.joined(separator: "&")
    }

    private static func safeList(_ value: String, values: Set<String>) -> Bool {
        let fields = value.split(separator: ",", omittingEmptySubsequences: false)
        return !fields.isEmpty && fields.count <= 32 && fields.allSatisfy { values.contains(String($0)) }
    }

    /// Fetches a small resource through a session that has no logging delegate.
    public static func data(
        for request: URLRequest, session: URLSession = .api,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy()
    ) async throws -> (Data, URLResponse) {
        guard isEnabled else { return try await securityPolicy.data(for: request, session: session) }
        let start = ContinuousClock.now
        func record(status: Int?, failure: String? = nil) {
            let elapsed = start.duration(to: .now).components
            self.record(
                method: request.httpMethod, path: request.url?.absoluteString, status: status,
                duration: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18, failure: failure
            )
        }
        do {
            let result = try await securityPolicy.data(for: request, session: session)
            record(status: (result.1 as? HTTPURLResponse)?.statusCode)
            return result
        } catch {
            record(status: nil, failure: Self.failure(error))
            throw error
        }
    }

    /// Called on a URLSession delegate queue; each transaction includes redirects and retries.
    /// Download sessions use the default source; policy-controlled API sessions supply theirs.
    @discardableResult
    public static func record(_ metrics: URLSessionTaskMetrics, source: FullNetworkLog.Source = .download) -> Bool {
        if FullNetworkLog.isEnabled, source == .download, let url = metrics.transactionMetrics.first?.request.url {
            FullNetworkLog.registerServer(url)
        }
        let recordedFull = FullNetworkLog.record(metrics, source: source)
        guard isEnabled else {
            if source == .api { recordTrouble(metrics) }
            return recordedFull
        }
        for transaction in metrics.transactionMetrics {
            let start = transaction.fetchStartDate ?? metrics.taskInterval.start
            let end = transaction.responseEndDate ?? metrics.taskInterval.end
            record(
                method: transaction.request.httpMethod,
                path: transaction.request.url?.absoluteString,
                status: (transaction.response as? HTTPURLResponse)?.statusCode,
                duration: max(0, end.timeIntervalSince(start))
            )
        }
        return !metrics.transactionMetrics.isEmpty
    }

    private static func recordTrouble(_ metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last else { return }
        let status = (last.response as? HTTPURLResponse)?.statusCode
        let duration = metrics.taskInterval.duration
        guard duration >= slow || status.map({ $0 >= 400 }) ?? true else { return }
        let path = redactedPath(last.request.url?.absoluteString)
        let answer = status.map(String.init) ?? "none"
        troubleLog.notice("\(path) status=\(answer) seconds=\(AppLog.fixed(duration, 2))")
    }

    /// Covers sessions that do not deliver transaction metrics. Restored tasks have unknown timing.
    public static func record(_ task: URLSessionTask, startedAt: ContinuousClock.Instant?) {
        if FullNetworkLog.isEnabled, let url = task.originalRequest?.url { FullNetworkLog.registerServer(url) }
        FullNetworkLog.record(task, startedAt: startedAt, source: .download)
        guard isEnabled else { return }
        let elapsed = startedAt?.duration(to: .now).components
        let duration = elapsed.map { Double($0.seconds) + Double($0.attoseconds) / 1e18 }
        record(
            method: task.originalRequest?.httpMethod, path: task.originalRequest?.url?.absoluteString,
            status: (task.response as? HTTPURLResponse)?.statusCode, duration: duration
        )
    }

    /// The error's type, domain and code only; messages and user info can contain URLs.
    static func failure(_ error: any Error) -> String {
        if let clientError = error as? ClientError {
            // The cause names the failing step ("Transport threw an error.", a middleware's type).
            return "ClientError(\(clientError.causeDescription)) " + failure(clientError.underlyingError)
        }
        let nsError = error as NSError
        return "\(type(of: error)) \(nsError.domain) \(nsError.code)"
    }

    static func record(method: String?, path: String?, status: Int?, duration: TimeInterval?, failure: String? = nil) {
        let methods: Set<String> = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "CONNECT", "TRACE"]
        let method = method.flatMap { methods.contains($0) ? $0 : nil } ?? "HTTP"
        let path = redactedPath(path)
        let status = status.map(String.init) ?? "failed(\(failure ?? "unknown"))"
        let milliseconds = duration.map { String($0 * 1_000) } ?? "unknown"
        logger.debug(
            "\(method, privacy: .public) \(path, privacy: .public) status=\(status, privacy: .public) duration_ms=\(milliseconds, privacy: .public)"
        )
    }
}

/// Logs the transport's response before response-transforming middleware runs.
struct NetworkLogMiddleware: ClientMiddleware {
    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        FullNetworkLog.registerServer(baseURL)
        guard NetworkLog.isEnabled else { return try await next(request, body, baseURL) }
        let start = ContinuousClock.now
        func record(status: Int?, failure: String? = nil) {
            let elapsed = start.duration(to: .now).components
            NetworkLog.record(
                method: request.method.rawValue, path: request.path, status: status,
                duration: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18, failure: failure
            )
        }
        do {
            let result = try await next(request, body, baseURL)
            record(status: result.0.status.code)
            return result
        } catch {
            record(status: nil, failure: NetworkLog.failure(error))
            throw error
        }
    }
}
#endif
