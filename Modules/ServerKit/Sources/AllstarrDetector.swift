import Foundation
import SongbirdModels

/// Asks a signed-in server whether it runs allstarr's client API.
/// A 404 means plain Jellyfin (or allstarr with the client API turned off).
public struct AllstarrDetector: Sendable {
    private let session: URLSession

    public init(session: URLSession = .api) {
        self.session = session
    }

    /// What `GET /allstarr/v1/session` says the server can do. Returns nil only when the server confirms the client
    /// API is absent with HTTP 404. Transport failures, other HTTP statuses and a session that can't be read are thrown
    /// for the caller to retry: a session that can't be read is never proof of a plain server (an account on allstarr
    /// whose session timed out on a weak line must not be turned into a plain one).
    ///
    /// `customHeaders` are the listener's own, for a server behind a protected address; they go with the request.
    public func capabilities(
        at address: URL, authorization: String,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(),
        customHeaders: CustomHeaders = CustomHeaders()
    ) async throws -> AllstarrCapabilities? {
        try Task.checkCancellation()
        #if DEBUG
        // Screenshot tours check every screen as plain Jellyfin (Jellyfin first) against an allstarr server.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugPlainJellyfin") { return nil }
        #endif
        var request = URLRequest(url: address.appending(path: "allstarr/v1/session"))
        request.timeoutInterval = 8
        customHeaders.apply(to: &request)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await securityPolicy.data(for: request, session: session)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw ServerError.unreachable }
        if http.statusCode == 404 { return nil }
        guard http.statusCode == 200 else {
            throw AllstarrServiceError.response(status: http.statusCode, data: data)
        }
        return try JSONDecoder().decode(AllstarrSession.self, from: data).capabilities
    }
}

/// `GET /allstarr/v1/session`: the server's features, the library's mark, how adds work and its build.
struct AllstarrSession: Decodable {
    let serverVersion: String?
    let build: String?
    let features: [String: Bool]
    let dashboard: AllstarrCapabilities.Dashboard?
    let library: AllstarrCapabilities.LibrarySource?
    let libraryAdditions: AllstarrCapabilities.LibraryAdditions?

    private enum CodingKeys: String, CodingKey {
        case serverVersion, build, features, dashboard, library, libraryAdditions
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        serverVersion = try fields.decodeIfPresent(String.self, forKey: .serverVersion)
        build = try fields.decodeIfPresent(String.self, forKey: .build)
        features = try fields.decode([String: Bool].self, forKey: .features)
        dashboard = try? fields.decodeIfPresent(AllstarrCapabilities.Dashboard.self, forKey: .dashboard)
        library = try? fields.decodeIfPresent(AllstarrCapabilities.LibrarySource.self, forKey: .library)
        libraryAdditions = try? fields.decodeIfPresent(
            AllstarrCapabilities.LibraryAdditions.self, forKey: .libraryAdditions)
    }

    /// The app's capability map: the session's features under their own names, and the older names the app still asks
    /// about answered from them, where another feature carries the same thing: rich lyrics come with lyric sources or
    /// the lyrics route, play counts with the facts. `playActivity` was an admin page and has no listener API; the
    /// server's titles carry no markers to turn off; it has no one-time dashboard link (`dashboardLink`), only the
    /// dashboard's address.
    var capabilities: AllstarrCapabilities {
        func on(_ names: String...) -> Bool { names.contains { features[$0] == true } }
        let older: [(AllstarrCapabilities.Feature, Bool)] = [
            (.titleMarkers, true), (.itemDetails, on("tracksFacts", "trackFacts")),
            (.lyricsRich, on("trackLyrics", "lyricsSources")), (.lyricsVersions, on("lyricsSources")),
            (.fixesMatch, on("trackMatch")), (.follow, on("artistFollow")), (.searchStream, on("search")),
            (.searchStreamRanked, on("search")), (.searchStreamRankedLibrary, on("search")),
            (.playCounts, on("tracksFacts", "trackFacts")), (.playActivity, false), (.dashboardLink, false),
        ]
        var all = features
        for (feature, isOn) in older { all[feature.rawValue] = isOn }
        return AllstarrCapabilities(
            serverVersion: serverVersion ?? "", apiVersion: 2, features: all, library: library,
            libraryAdditions: libraryAdditions, dashboard: dashboard, build: build
        )
    }
}
