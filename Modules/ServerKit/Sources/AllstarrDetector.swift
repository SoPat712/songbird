import SongbirdModels
import Foundation

/// Asks a signed-in server whether it runs allstarr's client API.
/// A 404 means plain Jellyfin (or allstarr with the client API turned off).
public struct AllstarrDetector: Sendable {
    private let session: URLSession

    public init(session: URLSession = .api) {
        self.session = session
    }

    /// Returns nil only when the server confirms the client API is absent with HTTP 404, for v1's list and for
    /// v2's session both. Transport failures, other HTTP statuses and invalid capabilities are thrown for the
    /// caller to retry.
    ///
    /// `prefersSession` is for an account already known to be on a server with v2: it asks `/allstarr/v2/session`
    /// alone, and v1's list only if that session isn't whole. A first look at a server, and a plain Jellyfin one,
    /// still ask v1's list first, so neither pays for a second request.
    ///
    /// `customHeaders` are the listener's own, for a server behind a protected address; they go with each request.
    public func capabilities(
        at address: URL, authorization: String,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(), prefersSession: Bool = false,
        customHeaders: CustomHeaders = CustomHeaders()
    ) async throws -> AllstarrCapabilities? {
        try Task.checkCancellation()
        #if DEBUG
        // Screenshot tours check every screen as plain Jellyfin (Jellyfin first) against an allstarr server.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugPlainJellyfin") { return nil }
        #endif
        if prefersSession, !AllstarrCapabilities.staysOnV1 {
            // A session that names the library's mark and how adds work (Allstarr 827f1058) says everything v1's
            // list did. An answer this build can't read, or an older session, falls through to v1's list.
            let found = try? await session(
                at: address, authorization: authorization, securityPolicy: securityPolicy, customHeaders: customHeaders
            )
            try Task.checkCancellation()
            if let found, found.isWhole { return found.capabilities }
        }
        var request = URLRequest(url: address.appending(path: "allstarr/v1/capabilities"))
        request.timeoutInterval = 8
        customHeaders.apply(to: &request)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await securityPolicy.data(for: request, session: session)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw ServerError.unreachable }
        if http.statusCode == 404 {
            // v1's list is gone from a server that has moved on to v2: Allstarr's release of 2026-11-22 dropped it,
            // and a fresh sign-in then read the 404 as "plain Jellyfin" and lost For You, lyrics search and the
            // rest. The session answers alone there. Only a server with no session either is plain Jellyfin; a
            // session that can't be read is a failure to try again, never proof of a plain server (an account
            // known to be on v2 whose session timed out on a weak line must not be turned into a plain one).
            return try await sessionAlone(
                at: address, authorization: authorization, securityPolicy: securityPolicy, customHeaders: customHeaders
            )
        }
        guard http.statusCode == 200 else {
            throw AllstarrServiceError.response(status: http.statusCode, data: data)
        }
        var capabilities = try JSONDecoder().decode(AllstarrCapabilities.self, from: data)
        // New features are announced only on v2's session: allstarr froze v1's list (2026-11-16). They join the same
        // map under the names v1 gave its v2 keys ("myLibraries" becomes "v2MyLibraries"); a v1 key keeps its value.
        // Asked only of servers that have v2 at all, and a failed read leaves the new features off until next time.
        if capabilities.supports(.v2Tracks) {
            let found = try? await session(
                at: address, authorization: authorization, securityPolicy: securityPolicy, customHeaders: customHeaders
            )
            try Task.checkCancellation()
            capabilities.build = found?.build
            for (name, isOn) in found?.features ?? [:] {
                let key = AllstarrSession.capabilityKey(for: name)
                if !key.isEmpty, capabilities.features[key] == nil { capabilities.features[key] = isOn }
            }
            #if DEBUG
            // `-SongbirdDebugCapsProbe`: what reading the session alone would change, before v1's list is dropped.
            if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugCapsProbe"), let found {
                // To standard error: a printed line is lost when the tour stops the app before its buffer fills.
                let line = "CAPSPROBE " + found.differences(from: capabilities).joined(separator: "; ") + "\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
            #endif
        }
        return capabilities
    }

    /// What the session alone says a server can do, for one without v1's list. Nil when it has no session either.
    private func sessionAlone(
        at address: URL, authorization: String, securityPolicy: TransportSecurityPolicy, customHeaders: CustomHeaders
    ) async throws -> AllstarrCapabilities? {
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

    /// The features and build from `GET /allstarr/v2/session`, or nil when the server has none to give.
    private func session(
        at address: URL, authorization: String, securityPolicy: TransportSecurityPolicy, customHeaders: CustomHeaders
    ) async throws -> AllstarrSession? {
        var request = URLRequest(url: address.appending(path: "allstarr/v2/session"))
        request.timeoutInterval = 5
        customHeaders.apply(to: &request)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await securityPolicy.data(for: request, session: session)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try JSONDecoder().decode(AllstarrSession.self, from: data)
    }
}

/// `GET /allstarr/v2/session`, and what v1's capabilities would say for the same server. v1's list is frozen and
/// goes when v1 does; the session then answers alone (Allstarr's 827f1058 added the library's mark and how adds
/// work, the two things only v1 carried).
struct AllstarrSession: Decodable {
    let serverVersion: String?
    let build: String?
    let features: [String: Bool]
    let dashboard: AllstarrCapabilities.Dashboard?
    let library: AllstarrCapabilities.LibrarySource?
    let libraryAdditions: AllstarrCapabilities.LibraryAdditions?
    /// Whether the answer names the library's mark and how adds work, even as nothing: an older server's session has
    /// neither key and can't stand in for v1's list.
    let isWhole: Bool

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
        isWhole = fields.contains(.library) && fields.contains(.libraryAdditions)
    }

    /// The name a v2 feature has in the app's capability map: "myLibraries" is "v2MyLibraries".
    static func capabilityKey(for name: String) -> String {
        guard let first = name.first else { return "" }
        return "v2" + first.uppercased() + name.dropFirst()
    }

    /// v1's feature names answered from v2's. Where v1 had a flag of its own, the v2 feature that carries the same
    /// thing stands for it: rich lyrics come with lyric sources or the lyrics route, play counts with the facts.
    /// `playActivity` was an admin page and has no listener API on v2; v2's titles carry no markers to turn off; v2 has
    /// no one-time dashboard link (`dashboardLink`), only the dashboard's address.
    ///
    /// Read beside v1's list on the test account and on a real one (`-SongbirdDebugCapsProbe`, 2026-11-19, Allstarr
    /// 827f1058), this gives every feature the app asks about the value v1 gives. v1 also names `playlistKinds`,
    /// `searchStreamScores` and four v2 keys of its own (`v2BatchConditional`, `v2BulkLyrics`, `v2PlaybackServing`,
    /// `v2TrackMetadata`), none of which the app reads. An account already known to be on such a server asks the
    /// session alone (`capabilities(at:prefersSession:)`).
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

    /// Where the session's own answer differs from capabilities read the old way, feature by feature.
    func differences(from old: AllstarrCapabilities) -> [String] {
        let new = capabilities
        var found: [String] = []
        for key in Set(old.features.keys).union(new.features.keys).sorted()
        where (old.features[key] ?? false) != (new.features[key] ?? false) {
            found.append("\(key): v1 \(old.features[key].map(String.init) ?? "absent"), session \(new.features[key].map(String.init) ?? "absent")")
        }
        if old.library != new.library { found.append("library differs: v1 \(old.library?.id ?? "none") \(old.library?.iconUrl ?? "-"), session \(new.library?.id ?? "none") \(new.library?.iconUrl ?? "-")") }
        if old.libraryAdditions != new.libraryAdditions { found.append("libraryAdditions differs") }
        if old.dashboard != new.dashboard { found.append("dashboard differs") }
        if old.serverVersion != new.serverVersion { found.append("serverVersion: v1 \(old.serverVersion), session \(new.serverVersion)") }
        return found.isEmpty ? ["no difference in \(new.features.count) features"] : found
    }
}
