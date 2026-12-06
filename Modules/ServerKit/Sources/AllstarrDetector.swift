import SongbirdModels
import Foundation

/// Asks a signed-in server whether it runs allstarr's client API.
/// A 404 means plain Jellyfin (or allstarr with the client API turned off).
public struct AllstarrDetector: Sendable {
    private let session: URLSession

    public init(session: URLSession = .api) {
        self.session = session
    }

    /// What `GET /allstarr/v2/session` says the server can do. Returns nil only when the server confirms the client
    /// API is absent with HTTP 404. Transport failures, other HTTP statuses and a session that can't be read are thrown
    /// for the caller to retry: a session that can't be read is never proof of a plain server (an account on allstarr
    /// whose session timed out on a weak line must not be turned into a plain one).
    ///
    /// `customHeaders` are the listener's own, for a server behind a protected address; they go with the request.
    public func capabilities(
        at address: URL, authorization: String,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(), customHeaders: CustomHeaders = CustomHeaders()
    ) async throws -> AllstarrCapabilities? {
        try Task.checkCancellation()
        #if DEBUG
        // Screenshot tours check every screen as plain Jellyfin (Jellyfin first) against an allstarr server.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugPlainJellyfin") { return nil }
        #endif
        var request = URLRequest(url: address.appending(path: "allstarr/v2/session"))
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

/// `GET /allstarr/v2/session`: the server's features, the library's mark, how adds work and its build.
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
        libraryAdditions = try? fields.decodeIfPresent(AllstarrCapabilities.LibraryAdditions.self, forKey: .libraryAdditions)
    }

    /// The name a v2 feature has in the app's capability map: "myLibraries" is "v2MyLibraries".
    static func capabilityKey(for name: String) -> String {
        guard let first = name.first else { return "" }
        return "v2" + first.uppercased() + name.dropFirst()
    }

    /// The app's capability map: each session feature under its `v2` key, and the older feature names the app still
    /// asks about answered from them. Where an older name had a flag of its own, the v2 feature that carries the same
    /// thing stands for it: rich lyrics come with lyric sources or the lyrics route, play counts with the facts.
    /// `playActivity` was an admin page and has no listener API on v2; v2's titles carry no markers to turn off; v2 has
    /// no one-time dashboard link (`dashboardLink`), only the dashboard's address.
    var capabilities: AllstarrCapabilities {
        func on(_ names: String...) -> Bool { names.contains { features[$0] == true } }
        let named: [(AllstarrCapabilities.Feature, Bool)] = [
            (.titleMarkers, true), (.itemDetails, on("tracksFacts", "trackFacts")), (.playback, on("playback")),
            (.lyricsRich, on("trackLyrics", "lyricsSources")), (.lyricsSources, on("lyricsSources")),
            (.lyricsVersions, on("lyricsSources")), (.fixesMatch, on("trackMatch")), (.reports, on("reports")),
            (.mixes, on("mixes")), (.releases, on("releases")), (.follow, on("artistFollow")),
            (.lyricsSearch, on("lyricsSearch")), (.searchStream, on("search")), (.searchStreamRanked, on("search")),
            (.searchStreamRankedLibrary, on("search")), (.events, on("events")), (.appearances, on("appearances")),
            (.similarAlbums, on("similarAlbums")), (.libraryAdditions, on("libraryAdditions")), (.stats, on("stats")),
            (.taste, on("taste")), (.history, on("history")), (.playCounts, on("tracksFacts", "trackFacts")),
            (.playActivity, false), (.historyImports, on("historyImports")), (.historyRecheck, on("historyRecheck")),
            (.dashboardLink, false), (.preferences, on("preferences")), (.karaokeModel, on("karaokeModel")),
        ]
        var all = Dictionary(uniqueKeysWithValues: named.map { ($0.0.rawValue, $0.1) })
        all["sound"] = on("sound")
        for (name, isOn) in features {
            let key = Self.capabilityKey(for: name)
            if !key.isEmpty { all[key] = isOn }
        }
        return AllstarrCapabilities(
            serverVersion: serverVersion ?? "", apiVersion: 2, features: all, library: library,
            libraryAdditions: libraryAdditions, dashboard: dashboard, build: build
        )
    }
}
