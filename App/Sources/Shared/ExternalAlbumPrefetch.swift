import Foundation
import Network
import ServerKit
import SongbirdModels

/// Warms visible streaming albums and shares their work with an album page and its retries.
@MainActor
final class ExternalAlbumPrefetcher {
    struct Request: Sendable {
        let id: String
        let accountID: UUID
        let connection: JellyfinConnection

        var key: Key {
            Key(
                id: id, accountID: accountID, address: connection.baseURL, userID: connection.userId,
                credentialGeneration: connection.credentialGeneration, musicLibraryIDs: connection.musicLibraryIds,
                isAllstarr: connection.isAllstarr
            )
        }
    }

    struct Key: Hashable, Sendable {
        let id: String
        let accountID: UUID
        let address: URL
        let userID: String
        let credentialGeneration: UUID?
        let musicLibraryIDs: [String]
        let isAllstarr: Bool
    }

    typealias Loader = @MainActor @Sendable (Request) async throws -> AlbumDetail
    typealias Wait = @Sendable (Duration) async throws -> Void

    /// The real wait. It's filled in inside `init`: a default argument of this main-actor class's initializer would be
    /// main-actor isolated, which a nonisolated async parameter can't take.
    nonisolated static func sleep(_ duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }

    private struct Pending {
        let request: Request
        var delay: Task<Void, Never>?
    }

    /// One album's running work. The pages waiting for it hold on to this, so they follow when it starts over.
    @MainActor
    private final class Load {
        let request: Request
        let isPrefetch: Bool
        var isRequested = false
        var token: UUID
        var task: Task<AlbumDetail, Error>

        init(request: Request, isPrefetch: Bool, token: UUID, task: Task<AlbumDetail, Error>) {
            self.request = request
            self.isPrefetch = isPrefetch
            self.token = token
            self.task = task
        }
    }

    private struct Cached {
        let detail: AlbumDetail
        let savedAt: ContinuousClock.Instant
    }

    private let loader: Loader
    private let delay: Duration
    private let lifetime: Duration
    private let now: @MainActor () -> ContinuousClock.Instant
    private let wait: Wait
    private var monitor: NWPathMonitor?
    private var networkAllowed = false
    /// What the phone was connected through at the last change: nil before the first one, empty while offline.
    private var route: String?
    private var visible: [UUID: Request] = [:]
    private var pending: [Key: Pending] = [:]
    private var ready: [Key] = []
    private var loads: [Key: Load] = [:]
    private var attempted: [Key: ContinuousClock.Instant] = [:]
    private var completed: [Key: Cached] = [:]
    private var listenersWaiting = 0

    init(
        loader: @escaping Loader, delay: Duration = .milliseconds(300), lifetime: Duration = .seconds(600),
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        wait: Wait? = nil, observesNetwork: Bool = false
    ) {
        self.loader = loader
        self.delay = delay
        self.lifetime = lifetime
        self.now = now
        self.wait = wait ?? Self.sleep
        if observesNetwork {
            let monitor = NWPathMonitor()
            self.monitor = monitor
            monitor.pathUpdateHandler = { [weak self] path in
                let connected = path.status == .satisfied
                let expensive = path.isExpensive || path.usesInterfaceType(.cellular)
                let constrained = path.isConstrained
                let interface = path.availableInterfaces.first?.name
                Task { @MainActor [weak self] in
                    self?.networkChanged(
                        connected: connected, expensive: expensive, constrained: constrained, interface: interface)
                }
            }
            monitor.start(queue: DispatchQueue(label: "me.joshpatra.songbird.album-prefetch-network"))
        }
    }

    isolated deinit {
        monitor?.cancel()
        for item in pending.values { item.delay?.cancel() }
        for item in loads.values { item.task.cancel() }
    }

    /// Each visible copy owns a token, so removing a duplicate row doesn't cancel another card.
    func appear(_ request: Request) -> UUID? {
        guard request.id.hasPrefix("ext-"), request.connection.isAllstarr else { return nil }
        let token = UUID()
        visible[token] = request
        schedule(request)
        return token
    }

    /// Queued work belongs to visible cards; a started request stays available to a later tap.
    func disappear(_ token: UUID?) {
        guard let token, let request = visible.removeValue(forKey: token),
            !visible.values.contains(where: { $0.key == request.key })
        else { return }
        removePending(request.key)
    }

    /// `interface` names what the phone is connected through, so a move from Wi-Fi to cellular is seen as one.
    func networkChanged(connected: Bool, expensive: Bool, constrained: Bool, interface: String? = nil) {
        networkAllowed = connected && !expensive && !constrained
        let newRoute = connected ? interface ?? "network" : ""
        if connected, let route, route != newRoute { restartRequestedLoads() }
        route = newRoute
        if networkAllowed {
            for request in visible.values { schedule(request) }
        } else {
            for key in Array(pending.keys) { removePending(key) }
            // Gone from the list at once: a page opened before the request noticed would have joined it and been told it
            // was cancelled. Its card may ask again as soon as the network allows.
            for (key, load) in loads where load.isPrefetch && !load.isRequested {
                loads[key] = nil
                attempted[key] = nil
                load.task.cancel()
            }
        }
    }

    /// A request sent over the old network is never answered and runs into its long limit, and every Retry joined it.
    /// The albums a page has asked for start over on the new one; pages already waiting get the new answer.
    private func restartRequestedLoads() {
        for load in loads.values where load.isRequested {
            let old = load.task
            (load.token, load.task) = work(for: load.request, isPrefetch: load.isPrefetch)
            old.cancel()
        }
    }

    /// Drops signed-out accounts, including late results from their outstanding work.
    func retainAccounts(_ accountIDs: Set<UUID>) {
        visible = visible.filter { accountIDs.contains($0.value.accountID) }
        for key in Array(pending.keys) where !accountIDs.contains(key.accountID) { removePending(key) }
        for key in Array(loads.keys) where !accountIDs.contains(key.accountID) {
            loads.removeValue(forKey: key)?.task.cancel()
        }
        attempted = attempted.filter { accountIDs.contains($0.key.accountID) }
        completed = completed.filter { accountIDs.contains($0.key.accountID) }
    }

    /// A synchronous memory hit lets the page's very first render skip its skeleton.
    func cached(_ request: Request) -> AlbumDetail? {
        guard let cached = completed[request.key], cached.savedAt.duration(to: now()) < lifetime else { return nil }
        return cached.detail
    }

    /// Drops a copy that turned out wrong and asks again right away while its album is still on screen, rather than
    /// answering every tap with it for the rest of its ten minutes.
    func replace(_ request: Request) {
        completed[request.key] = nil
        attempted[request.key] = nil
        if visible.values.contains(where: { $0.key == request.key }) { schedule(request) }
    }

    /// Foreground reads bypass the queue and promote an existing task through `task.value`.
    /// A timeout stops waiting without cancelling the shared request, so Retry joins the same work.
    func load(_ request: Request, usesCache: Bool = true, timeout: Duration? = nil) async throws -> AlbumDetail {
        try Task.checkCancellation()
        if usesCache, let cached = cached(request) { return cached }
        listenersWaiting += 1
        defer {
            listenersWaiting -= 1
            drain()
        }
        removePending(request.key)
        let load = loads[request.key] ?? start(request, isPrefetch: false)
        load.isRequested = true
        let (results, continuation) = AsyncStream<Result<AlbumDetail, Error>>.makeStream()
        let waiter = Task {
            var followed: Task<AlbumDetail, Error>
            var result: Result<AlbumDetail, Error>
            repeat {
                followed = load.task
                result = await followed.result
                // Started over after a network change: the answer is the new request's.
            } while followed != load.task
            continuation.yield(result)
        }
        let timer: Task<Void, Never>? = timeout.map { timeout in
            Task { [wait] in
                do {
                    try await wait(timeout)
                    continuation.yield(.failure(URLError(.timedOut)))
                } catch {}
            }
        }
        defer {
            waiter.cancel()
            timer?.cancel()
            continuation.finish()
        }
        return try await withTaskCancellationHandler {
            var iterator = results.makeAsyncIterator()
            guard let result = await iterator.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return try result.get()
        } onCancel: {
            continuation.finish()
        }
    }

    private func schedule(_ request: Request) {
        let key = request.key
        let instant = now()
        attempted = attempted.filter { $0.value.duration(to: instant) < lifetime }
        completed = completed.filter { $0.value.savedAt.duration(to: instant) < lifetime }
        guard networkAllowed, !DataSaver.isOn, attempted[key] == nil, completed[key] == nil,
            loads[key] == nil, pending[key] == nil
        else { return }
        pending[key] = Pending(request: request)
        pending[key]?.delay = Task { [weak self, wait, delay] in
            do { try await wait(delay) } catch { return }
            guard !Task.isCancelled, let self, self.pending[key] != nil else { return }
            self.ready.append(key)
            self.drain()
        }
    }

    private func removePending(_ key: Key) {
        pending.removeValue(forKey: key)?.delay?.cancel()
        ready.removeAll { $0 == key }
    }

    private func drain() {
        guard networkAllowed, !DataSaver.isOn, listenersWaiting == 0 else { return }
        while loads.values.filter({ $0.isPrefetch }).count < 2, let key = ready.first {
            ready.removeFirst()
            guard let item = pending.removeValue(forKey: key) else { continue }
            _ = start(item.request, isPrefetch: true)
        }
    }

    private func start(_ request: Request, isPrefetch: Bool) -> Load {
        if isPrefetch { attempted[request.key] = now() }
        let (token, task) = work(for: request, isPrefetch: isPrefetch)
        let load = Load(request: request, isPrefetch: isPrefetch, token: token, task: task)
        loads[request.key] = load
        return load
    }

    private func work(for request: Request, isPrefetch: Bool) -> (token: UUID, task: Task<AlbumDetail, Error>) {
        let key = request.key
        let token = UUID()
        let task = Task(priority: isPrefetch ? .background : .userInitiated) { [weak self, loader] in
            do {
                try Task.checkCancellation()
                let detail = try await loader(request)
                try Task.checkCancellation()
                self?.finished(key, token: token, detail: detail)
                return detail
            } catch {
                self?.finished(key, token: token, detail: nil)
                throw error
            }
        }
        return (token, task)
    }

    private func finished(_ key: Key, token: UUID, detail: AlbumDetail?) {
        guard loads[key]?.token == token else { return }
        loads[key] = nil
        if let detail {
            completed[key] = Cached(detail: detail, savedAt: now())
        }
        drain()
    }
}

// The native test target shares the scheduling core; the screen cache and view hooks stay in the app.
#if os(iOS)
import SwiftUI

extension ExternalAlbumPrefetcher {
    // Made on first use in a main-actor function, not in a `static let` initializer: Swift 6.2 can't evaluate main-actor
    // default arguments there ("default argument cannot be both main actor-isolated and @concurrent").
    @MainActor private static var made: ExternalAlbumPrefetcher?

    @MainActor static var shared: ExternalAlbumPrefetcher {
        if let made { return made }
        let prefetcher = ExternalAlbumPrefetcher(loader: loadAlbum, observesNetwork: true)
        made = prefetcher
        return prefetcher
    }

    @MainActor private static func loadAlbum(_ request: Request) async throws -> AlbumDetail {
        let detail = try await request.connection.musicLibrary.album(id: request.id, includesMoreFromArtist: false)
        await ScreenResponseCache.save(detail, accountID: request.accountID, key: "album:\(request.id)")
        return detail
    }
}

extension View {
    /// Warms an external album while this card is visible, without changing its presentation.
    func prefetchExternalAlbum(id: String?) -> some View {
        modifier(ExternalAlbumPrefetchVisibility(id: id))
    }
}

private struct ExternalAlbumPrefetchVisibility: ViewModifier {
    let id: String?
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var token: UUID?
    @State private var isVisible = false

    func body(content: Content) -> some View {
        let connection = accounts?.currentConnection
        let source = LibrarySourceID(accountID: accounts?.currentAccountId, connection: connection)
        content
            .onScrollVisibilityChange(threshold: 0.1) { visible in
                isVisible = visible
                if !visible {
                    ExternalAlbumPrefetcher.shared.disappear(token)
                    token = nil
                }
            }
            .task(
                id: Identity(
                    id: id, source: source, credentials: connection?.credentialGeneration, isVisible: isVisible)
            ) {
                ExternalAlbumPrefetcher.shared.disappear(token)
                token = nil
                guard let accounts else { return }
                await AccountResponseCache.shared.use(accounts)
                guard !Task.isCancelled else { return }
                let prefetcher = ExternalAlbumPrefetcher.shared
                prefetcher.retainAccounts(Set(accounts.accounts.map(\.id)))
                guard isVisible, let id, id.hasPrefix("ext-"),
                    let accountID = source.accountID, let connection, connection.isAllstarr
                else { return }
                token = prefetcher.appear(.init(id: id, accountID: accountID, connection: connection))
            }
            .onChange(of: accounts?.accounts.map(\.id)) {
                ExternalAlbumPrefetcher.shared.retainAccounts(Set(accounts?.accounts.map(\.id) ?? []))
            }
            .onDisappear {
                ExternalAlbumPrefetcher.shared.disappear(token)
                token = nil
                isVisible = false
            }
    }

    private struct Identity: Hashable {
        let id: String?
        let source: LibrarySourceID
        let credentials: UUID?
        let isVisible: Bool
    }
}
#endif
