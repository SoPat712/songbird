import CryptoKit
import Foundation
import SongbirdModels
import Synchronization

actor ArtworkDiskCache {
    static let shared = ArtworkDiskCache(
        keptDirectory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("Songbird/KeptArtwork", isDirectory: true)
    )

    private struct Entry: Sendable {
        let bytes: Int
        let lastAccess: Date
        let persistedAccess: Date
        let revision = UUID()
    }

    private let directory: URL?
    /// Where the covers of downloaded songs are kept: outside Caches, which iOS empties when the phone runs short
    /// of space, and outside the cover limit, which trims the covers seen least recently. A downloaded song is
    /// there to be played with no server, and its cover with it.
    private let keptDirectory: URL?
    private var isLeftOutOfBackups = false
    private var startup: Task<[URL: Entry], Never>?
    private let session: URLSession
    private let requests = ArtworkRequestPool<ArtworkRequestKey, Data>()
    private var entries: [URL: Entry]?
    /// Covers read from disk before the index was built, recorded as used once it is.
    private var pendingAccess: [URL: Int] = [:]
    private var diskBytes = 0
    private var trimTask: Task<Void, Never>?
    private var metadataRevision: UInt64 = 0
    /// Settings › Storage chooses the limit.
    private var limit: CoverCacheLimit
    /// How a cover that failed on a dropped connection or a busy server is asked for again.
    private let retries: NetworkRetryPolicy

    init(
        directory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("Artwork", isDirectory: true),
        keptDirectory: URL? = nil,
        session: URLSession? = nil,
        limit: CoverCacheLimit = .saved(),
        retries: NetworkRetryPolicy = .standard
    ) {
        self.directory = directory
        self.keptDirectory = keptDirectory
        self.limit = limit
        self.retries = retries

        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            // A grid of covers asks for dozens at once; a server without HTTP/2 serves them over separate
            // connections. Service artwork through allstarr can take a second or two on a first fetch, and with
            // six connections later covers waited up to 5 s in the app before being sent.
            configuration.httpMaximumConnectionsPerHost = 12
            // The delegate lets through a server whose certificate the listener chose to trust (`ServerTrust`).
            self.session = URLSession(
                configuration: configuration.gatedByOfflineMode(),
                delegate: ServerTrustDelegate.shared, delegateQueue: nil
            )
        }
    }

    func data(
        for url: URL, authorizer: ArtworkAuthorization? = nil,
        authorizationRevision: UInt64 = 0
    ) async throws -> Data {
        try ArtworkRedirectDelegate.validate(url, authorizer: authorizer)
        let key = ArtworkRequestKey(url: url, authorizationRevision: authorizationRevision)
        return try await requests.value(for: key) {
            try await self.readOrDownload(url, authorizer: authorizer)
        }
    }

    func remove(for url: URL) async {
        await prepare()
        guard let file = fileURL(for: url) else { return }
        removeFile(file)
    }

    /// Keeps the cover at `url` for good, fetching it first when it isn't on the phone: a downloaded song's cover.
    /// Returns whether it is kept now.
    @discardableResult
    func keep(_ url: URL, authorizer: ArtworkAuthorization?, savesData: Bool = DataSaver.isOn) async -> Bool {
        guard let kept = fileURL(for: url, in: keptDirectory), let keptDirectory else { return false }
        if Self.exists(kept) { return true }
        // Low data mode answers with the half-width cover. That one is kept under its own address, for offline;
        // under this one it would stand in for the full cover long after the mode is off.
        if savesData, fileURL(for: url).map(Self.exists) != true, let small = DataSaver.smallCover(url),
            let keptSmall = fileURL(for: small, in: keptDirectory)
        {
            if !Self.exists(keptSmall), let data = try? await data(for: small, authorizer: authorizer) {
                _ = write(data, to: keptSmall, in: keptDirectory)
            }
            return false
        }
        guard let data = try? await data(for: url, authorizer: authorizer) else { return false }
        return write(data, to: kept, in: keptDirectory)
    }

    private static func exists(_ file: URL) -> Bool {
        FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
    }

    private func write(_ data: Data, to file: URL, in keptDirectory: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: keptDirectory, withIntermediateDirectories: true)
            leaveOutOfBackups(keptDirectory)
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// The covers come from the server again, like the downloads they belong to, so a backup needn't hold them.
    private func leaveOutOfBackups(_ keptDirectory: URL) {
        guard !isLeftOutOfBackups else { return }
        var folder = keptDirectory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        isLeftOutOfBackups = (try? folder.setResourceValues(values)) != nil
    }

    /// Removes the kept covers that none of `urls` names any more, after downloads were removed.
    func keepOnly(_ urls: [URL]) async {
        guard let keptDirectory, Self.exists(keptDirectory) else { return }
        leaveOutOfBackups(keptDirectory)
        let wanted = Set(urls.compactMap { fileURL(for: $0, in: keptDirectory)?.lastPathComponent })
        let files =
            (try? FileManager.default.contentsOfDirectory(at: keptDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !wanted.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Bytes of covers on disk.
    func byteCount() async -> Int64 {
        await prepare()
        return Int64(diskBytes)
    }

    /// Bytes of the covers kept for downloaded songs, which neither the limit nor Clear Cache removes.
    func keptByteCount() async -> Int64 {
        guard let keptDirectory else { return 0 }
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: keptDirectory, includingPropertiesForKeys: [.fileSizeKey]
            )) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Removes every cover from disk; images on screen stay in memory.
    func removeAll() async {
        await prepare()
        for file in entries?.keys.map({ $0 }) ?? [] { removeFile(file) }
    }

    /// Rereads the saved limit and trims right away when it went down.
    func applyLimit() async {
        await prepare()
        limit = .saved()
        scheduleTrim()
    }

    private func readOrDownload(
        _ url: URL, authorizer: ArtworkAuthorization?
    ) async throws -> Data {
        try ArtworkRedirectDelegate.validate(url, authorizer: authorizer)
        try Task.checkCancellation()
        let file = fileURL(for: url)
        // A saved cover is read at once; the folder's index is only needed for trimming, so a cold
        // launch doesn't make every visible cover wait for a scan of the whole folder.
        if let file, let data = try? Data(contentsOf: file, options: .mappedIfSafe), !data.isEmpty {
            #if DEBUG
            if FullNetworkLog.isEnabled {
                if authorizer?.headers(for: url) != nil { FullNetworkLog.registerServer(url) }
                FullNetworkLog.recordCacheHit(url: url, source: .image)
            }
            #endif
            if entries != nil {
                touch(file, bytes: data.count)
            } else {
                pendingAccess[file] = data.count
                if startup == nil { Task { await self.prepare() } }
            }
            return data
        }
        // A downloaded song's cover is kept apart, where neither iOS nor the cover limit removes it.
        if let kept = fileURL(for: url, in: keptDirectory),
            let data = try? Data(contentsOf: kept, options: .mappedIfSafe), !data.isEmpty
        {
            return data
        }
        // Low data mode: a cover that isn't here is fetched at half its width, about a quarter of the bytes, and
        // saved under that address, so the full one is still fetched once the mode is off. Offline, a cover saved
        // that way is better than none.
        if let small = DataSaver.smallCover(url) {
            if DataSaver.isOn { return try await readOrDownload(small, authorizer: authorizer) }
            if OfflineGate.isClosed {
                for file in [fileURL(for: small), fileURL(for: small, in: keptDirectory)].compactMap(\.self) {
                    if let data = try? Data(contentsOf: file, options: .mappedIfSafe), !data.isEmpty { return data }
                }
            }
        }

        let delegate = ArtworkRedirectDelegate(authorizer: authorizer)
        let request = delegate.authorizedRequest(URLRequest(url: url))
        #if DEBUG
        if FullNetworkLog.isEnabled, authorizer?.headers(for: url) != nil { FullNetworkLog.registerServer(url) }
        #endif
        let session = session
        // The delegate checks every try's redirects, and a cover scrolled away cancels its retries.
        let (data, response) = try await retries.run { _ -> NetworkAttemptResult<(Data, URLResponse)> in
            let (body, answer) = try await session.data(for: request, delegate: delegate)
            return NetworkRetryPolicy.outcome(body, answer)
        }
        guard let finalURL = response.url else { throw URLError(.badURL) }
        try ArtworkRedirectDelegate.validate(finalURL, authorizer: authorizer)
        try Task.checkCancellation()
        if let response = response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            // "No such picture" is told apart from a server that is failing: the first is noted (`CoverVersions`).
            throw URLError(response.statusCode == 404 ? .fileDoesNotExist : .badServerResponse)
        }
        guard !data.isEmpty else { throw URLError(.zeroByteResource) }

        if let file, let directory, Int64(data.count) <= limit.bytes, Self.keepsOnDisk(response) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
                await prepare()
                record(file, bytes: data.count, access: .now, persistedAccess: .now)
                scheduleTrim()
            } catch {
                // A full or unavailable disk must not prevent displaying downloaded artwork.
            }
        }
        return data
    }

    /// allstarr marks covers that will change, such as a mix's placeholder while its songs' artwork loads, as
    /// short-lived ("private, max-age=60"). Keeping those on disk would show the placeholder for good, so only
    /// allstarr's long-lived covers are saved. Jellyfin's covers are saved as before.
    static func keepsOnDisk(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse, let url = http.url,
            url.path(percentEncoded: false).contains("/allstarr/")
        else { return true }
        let directives = (http.value(forHTTPHeaderField: "Cache-Control") ?? "")
            .lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if directives.contains("no-store") || directives.contains("no-cache") { return false }
        if let maxAge = directives.first(where: { $0.hasPrefix("max-age=") }).flatMap({ Int($0.dropFirst(8)) }) {
            return maxAge >= 3_600
        }
        return true
    }

    /// Builds the folder's index the first time trimming, sizing or removal needs it.
    private func prepare() async {
        guard entries == nil else { return }
        let startup =
            startup
            ?? Task.detached(priority: .utility) { [directory] in
                guard let directory else { return [:] }
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                return (try? Self.loadEntries(directory)) ?? [:]
            }
        self.startup = startup
        let loaded = await startup.value
        guard entries == nil else { return }
        entries = loaded
        diskBytes = loaded.values.reduce(0) { $0 + $1.bytes }
        self.startup = nil
        for (file, bytes) in pendingAccess where loaded[file] != nil { touch(file, bytes: bytes) }
        pendingAccess = [:]
        scheduleTrim()
    }

    private func record(_ file: URL, bytes: Int, access: Date, persistedAccess: Date) {
        metadataRevision &+= 1
        diskBytes += bytes - (entries?[file]?.bytes ?? 0)
        entries?[file] = Entry(bytes: bytes, lastAccess: access, persistedAccess: persistedAccess)
    }

    private func touch(_ file: URL, bytes: Int) {
        let now = Date.now
        var persisted = entries?[file]?.persistedAccess ?? .distantPast
        // Persist recency at most once a minute to avoid a write on every cache hit.
        if now.timeIntervalSince(persisted) >= 60 {
            if (try? FileManager.default.setAttributes(
                [.modificationDate: now], ofItemAtPath: file.path(percentEncoded: false))) != nil
            {
                persisted = now
            }
        }
        record(file, bytes: bytes, access: now, persistedAccess: persisted)
        scheduleTrim()
    }

    private func removeFile(_ file: URL) {
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            guard !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return }
        }
        diskBytes -= entries?.removeValue(forKey: file)?.bytes ?? 0
    }

    private func scheduleTrim() {
        guard trimTask == nil, Int64(diskBytes) > limit.bytes, let entries else { return }
        let revision = metadataRevision
        trimTask = Task.detached(priority: .utility) { [weak self] in
            // Sorting the metadata snapshot never occupies the actor serving artwork reads.
            let oldest = entries.sorted { $0.value.lastAccess < $1.value.lastAccess }
            for (file, entry) in oldest {
                guard let self, await self.evict(file, revision: entry.revision) else { break }
            }
            await self?.finishTrim(revision: revision)
        }
    }

    private func evict(_ file: URL, revision: UUID) -> Bool {
        guard Int64(diskBytes) > limit.trimmedBytes else { return false }
        // Reads and replacement downloads can make a snapshot candidate recent while sorting runs.
        if entries?[file]?.revision == revision { removeFile(file) }
        return true
    }

    private func finishTrim(revision: UInt64) {
        trimTask = nil
        // Retry new work, but do not spin if the disk refuses to remove old files.
        if metadataRevision != revision { scheduleTrim() }
    }

    private func fileURL(for url: URL) -> URL? { fileURL(for: url, in: directory) }

    private func fileURL(for url: URL, in directory: URL?) -> URL? {
        guard let directory else { return nil }
        let digits = Array("0123456789abcdef".utf8)
        var hash: [UInt8] = []
        hash.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(ArtworkCacheIdentity.url(for: url).absoluteString.utf8)) {
            hash.append(digits[Int(byte >> 4)])
            hash.append(digits[Int(byte & 0x0f)])
        }
        return directory.appendingPathComponent(String(decoding: hash, as: UTF8.self)).appendingPathExtension("artwork")
    }

    private static func loadEntries(_ directory: URL) throws -> [URL: Entry] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: .skipsHiddenFiles
        )
        var entries: [URL: Entry] = [:]
        for file in files {
            guard file.pathExtension == "artwork",
                let values = try? file.resourceValues(forKeys: keys),
                values.isRegularFile == true
            else { continue }
            let access = values.contentModificationDate ?? .distantPast
            entries[file] = Entry(bytes: values.fileSize ?? 0, lastAccess: access, persistedAccess: access)
        }
        return entries
    }
}

/// The covers kept on disk, for Settings › Storage.
public enum ArtworkStorage {
    /// Bytes of covers on disk.
    public static func byteCount() async -> Int64 { await ArtworkDiskCache.shared.byteCount() }

    /// Bytes of the covers kept for downloaded songs, which Clear Cache leaves alone.
    public static func keptByteCount() async -> Int64 { await ArtworkDiskCache.shared.keptByteCount() }

    /// Removes every cover from disk.
    public static func removeAll() async { await ArtworkDiskCache.shared.removeAll() }

    /// Applies the saved limit, trimming right away when it went down.
    public static func applyLimit() async { await ArtworkDiskCache.shared.applyLimit() }
}

final class ArtworkRedirectDelegate: NSObject, URLSessionTaskDelegate {
    private let authorizer: ArtworkAuthorization?
    private let headerNames = Mutex<Set<String>>(["Authorization"])

    init(authorizer: ArtworkAuthorization?) {
        self.authorizer = authorizer
    }

    #if DEBUG
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        FullNetworkLog.record(metrics, source: .image)
    }
    #endif

    func authorizedRequest(_ request: URLRequest) -> URLRequest {
        let headers = request.url.flatMap { authorizer?.headers(for: $0) } ?? [:]
        let names = headerNames.withLock { names in
            names.formUnion(headers.keys)
            return names
        }
        var request = request
        // Redirect requests may inherit headers from a previously authorized image route.
        for name in names { request.setValue(nil, forHTTPHeaderField: name) }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    static func validate(_ url: URL, authorizer: ArtworkAuthorization? = nil) throws {
        guard let scheme = url.scheme?.lowercased(), url.host(percentEncoded: false) != nil,
            scheme == "https" || scheme == "http"
        else { throw URLError(.badURL) }
        if scheme == "http", !url.isPrivateNetworkAddress, authorizer?.allowsInsecureHTTP(for: url) != true {
            throw URLError(.appTransportSecurityRequiresSecureConnection)
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let url = request.url, (try? Self.validate(url, authorizer: authorizer)) != nil else { return nil }
        return authorizedRequest(request)
    }

    /// The same answer about a server's certificate on a session that has no delegate to give it.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        ServerTrust.shared.answer(challenge, completionHandler: completionHandler)
    }
}
