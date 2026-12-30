import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime
import OpenAPIURLSession
import SongbirdModels

/// Loads the library independently of the services' ranked search snapshots.
public struct AllstarrSearchStream: Sendable {
    /// One independently completed part of a search.
    public enum Update: Sendable {
        /// The ranked library answer, or nil if its request failed.
        case library(SearchResults?)
        /// A full replacement in the server's relevance order.
        case snapshot(RankedSearchSnapshot)
        /// The services finished, failed or reached the deadline.
        case finished
    }

    private let connection: JellyfinConnection
    private let session: URLSession
    private let streamDuration: Duration
    private let secondLookPause: Duration

    /// Uses the account's authorization and URL permissions. Snapshots stop coming after ten seconds at most;
    /// leaving the results or changing the term cancels the stream sooner. `secondLookPause` is how long a busy server
    /// is left alone before it is asked again.
    public init(
        connection: JellyfinConnection, session: URLSession = .api, streamDuration: Duration = .seconds(10),
        secondLookPause: Duration = .seconds(1)
    ) {
        self.connection = connection
        self.session = session
        self.streamDuration = min(streamDuration, .seconds(10))
        self.secondLookPause = secondLookPause
    }

    /// Whether this term can search services independently. Single characters search only the library.
    public func streamsServices(for term: String, capabilities: AllstarrCapabilities?) -> Bool {
        supportsStream(capabilities) && JellyfinLibrary.searchableTerm(term).count > 1
    }

    /// Searches the library alone without the feature, otherwise delivers both requests independently. With
    /// `looksTwice` an answer with hardly a song, given before most services had said anything, is followed by a
    /// second one.
    public func search(
        _ term: String, limit: Int = 40, capabilities: AllstarrCapabilities?, looksTwice: Bool = false,
        receive: @escaping @Sendable (Update) async -> Void
    ) async {
        let scoped = supportsStream(capabilities)
        let streaming = streamsServices(for: term, capabilities: capabilities)
        let librarySource = SearchResultSource.library(connection: connection, capabilities: capabilities)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let library = JellyfinLibrary(
                    connection: connection, transport: URLSessionTransport(configuration: .init(session: session))
                )
                let results = try? await library.search(term, limit: limit, libraryOnly: scoped, session: session)
                guard !Task.isCancelled else { return }
                await receive(.library(results?.labelingLibrary(librarySource)))
            }
            if streaming {
                group.addTask {
                    try? await read(
                        term, limit: limit, library: librarySource, looksTwice: looksTwice, receive: receive)
                    guard !Task.isCancelled else { return }
                    await receive(.finished)
                }
            }
        }
    }

    /// Whether this term can be looked for on chosen services alone.
    public func searchesSources(for term: String, capabilities: AllstarrCapabilities?) -> Bool {
        streamsServices(for: term, capabilities: capabilities) && capabilities?.supports(.searchSources) == true
    }

    /// Searches these services alone, by the IDs their hits name, and delivers their snapshots until the last one has
    /// come or the deadline passes. The connected library can be one of them. `looksTwice` as in the search of
    /// everything.
    public func search(
        _ term: String, sources: [String], limit: Int, capabilities: AllstarrCapabilities?, looksTwice: Bool = false,
        receive: @escaping @Sendable (RankedSearchSnapshot) async -> Void
    ) async throws {
        guard !sources.isEmpty, searchesSources(for: term, capabilities: capabilities) else { return }
        let library = SearchResultSource.library(connection: connection, capabilities: capabilities)
        try await read(term, limit: limit, sources: sources, library: library, looksTwice: looksTwice) { update in
            if case .snapshot(let snapshot) = update { await receive(snapshot) }
        }
    }

    /// The server's own best match, as soon as it names one: it does so only once it is sure. Nil on a server that
    /// leaves the choice to the app, and when none has come by the `deadline`.
    public func rankedTop(
        for term: String, capabilities: AllstarrCapabilities?, deadline: Duration = .seconds(3)
    ) async -> SearchHit? {
        guard capabilities?.supports(.rankedSearch) == true, streamsServices(for: term, capabilities: capabilities)
        else { return nil }
        let library = SearchResultSource.library(connection: connection, capabilities: capabilities)
        let tops = AsyncStream<SearchHit>.makeStream()
        return await withTaskGroup(of: Void.self) { group in
            group.addTask {
                try? await readLines(term, limit: 10, sources: [], librarySource: library) { update in
                    if case .snapshot(let snapshot) = update, let top = snapshot.top { tops.continuation.yield(top) }
                }
                tops.continuation.finish()
            }
            group.addTask {
                try? await Task.sleep(for: deadline)
                tops.continuation.finish()
            }
            defer { group.cancelAll() }
            for await top in tops.stream { return top }
            return nil
        }
    }

    private func supportsStream(_ capabilities: AllstarrCapabilities?) -> Bool {
        connection.isAllstarr && capabilities?.supports(.search) == true
    }

    private func read(
        _ term: String, limit: Int, sources: [String] = [], library: SearchResultSource?, looksTwice: Bool,
        receive: @escaping @Sendable (Update) async -> Void
    ) async throws {
        guard looksTwice else {
            return try await readOnce(term, limit: limit, sources: sources, library: library, receive: receive)
        }
        let answers = SearchSecondLook()
        try await readOnce(term, limit: limit, sources: sources, library: library) { update in
            if case .snapshot(let snapshot) = update { await receive(.snapshot(await answers.take(snapshot))) }
        }
        guard await answers.isNeeded else { return }
        try await Task.sleep(for: secondLookPause)
        // A second answer that fails leaves the first one standing.
        try? await readOnce(term, limit: limit, sources: sources, library: library) { update in
            if case .snapshot(let snapshot) = update, let taken = await answers.takeAgain(snapshot) {
                await receive(.snapshot(taken))
            }
        }
        try Task.checkCancellation()
        if let end = await answers.end() { await receive(.snapshot(end)) }
    }

    private func readOnce(
        _ term: String, limit: Int, sources: [String], library: SearchResultSource?,
        receive: @escaping @Sendable (Update) async -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await readLines(term, limit: limit, sources: sources, librarySource: library, receive: receive)
            }
            group.addTask {
                try await Task.sleep(for: streamDuration)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private func readLines(
        _ term: String, limit: Int, sources: [String], librarySource: SearchResultSource?,
        receive: @escaping @Sendable (Update) async -> Void
    ) async throws {
        let request = try AllstarrSearch.request(term: term, limit: limit, sources: sources, connection: connection)
        let (bytes, response) = try await connection.securityPolicy.bytes(for: request, session: session)
        defer { bytes.task.cancel() }
        // The policy's task delegate records API metrics when this stream completes or is cancelled.
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("application/x-ndjson") == true
        else {
            throw URLError(.badServerResponse)
        }
        let task = bytes.task
        try await withTaskCancellationHandler {
            var lastRevision: Int?
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                let snapshot = try AllstarrSearch.snapshot(
                    from: Data(line.utf8), connection: connection, library: librarySource)
                if let lastRevision, snapshot.revision <= lastRevision { continue }
                try Task.checkCancellation()
                lastRevision = snapshot.revision
                await receive(.snapshot(snapshot))
                if snapshot.done { return }
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// The library's answer for one query, kept until the services' first snapshot replaces it.
public struct SearchStreamResults: Sendable {
    /// The library's results.
    public private(set) var results = SearchResults(top: nil, merged: [])
    /// Whether the library request failed, independently of the service stream.
    public private(set) var libraryFailed = false
    private let requestID: UUID

    /// Starts an empty accumulator for one query generation.
    public init(requestID: UUID) {
        self.requestID = requestID
    }

    /// Rejects stale generations and drops repeated item identities.
    @discardableResult
    public mutating func receive(_ update: AllstarrSearchStream.Update, requestID: UUID) -> Bool {
        guard self.requestID == requestID else { return false }
        switch update {
        case .library(let library):
            libraryFailed = library == nil
            var seen: Set<String> = []
            results.merged = (library?.merged ?? []).filter { seen.insert($0.id).inserted }
            results.top = library?.top
            results.sources = library?.sources ?? [:]
        case .snapshot:
            return false
        case .finished:
            break
        }
        return true
    }
}

/// Adds the ungenerated scope query item while retaining generated search serialization and ranking.
struct AllstarrLibrarySearchTransport: ClientTransport {
    private let transport: TransportSecurityClientTransport

    init(connection: JellyfinConnection, session: URLSession) {
        transport = TransportSecurityClientTransport(
            policy: connection.securityPolicy, transport: URLSessionTransport(configuration: .init(session: session))
        )
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        if operationID == Operations.GetItems.id {
            request.path =
                (request.path ?? "/Items") + (request.path?.contains("?") == true ? "&" : "?") + "allstarrScope=library"
        }
        return try await transport.send(request, body: body, baseURL: baseURL, operationID: operationID)
    }
}

extension SearchResultSource {
    /// The connected library as a search source; nil on plain Jellyfin and on servers that don't describe it.
    public static func library(
        connection: JellyfinConnection?, capabilities: AllstarrCapabilities?
    ) -> SearchResultSource? {
        guard connection?.isAllstarr == true, let library = capabilities?.library else { return nil }
        return SearchResultSource(id: library.id, name: library.name)
    }
}

extension SearchResults {
    /// Credits unattributed results outside allstarr's ext- range to the library; streamed ones stay unlabeled.
    public func labelingLibrary(_ library: SearchResultSource?) -> SearchResults {
        guard let library else { return self }
        var labeled = self
        for hit in [top].compactMap({ $0 }) + merged {
            labeled.sources[hit.id] = SearchResultSource.resolved(sources[hit.id], for: hit, library: library)
        }
        return labeled
    }
}

extension SearchResultSource {
    /// The one search source fallback: the server's own, else the library's for a non-ext- item. Linked services
    /// stay with the item even when its own source falls back to the library's.
    static func resolved(
        _ source: SearchResultSource?, for hit: SearchHit, library: SearchResultSource?,
        alsoOn: [SearchResultSource] = [],
        namesakes: [SearchNamesake] = []
    ) -> SearchResultSource? {
        guard var result = source ?? (hit.rankedSearchID.hasPrefix("ext-") ? nil : library) else { return nil }
        if !alsoOn.isEmpty { result.alsoOn = alsoOn.filter { $0.id != result.id } }
        if !namesakes.isEmpty { result.namesakes = namesakes }
        return result
    }
}
