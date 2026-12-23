import Foundation
import OpenAPIRuntime
import SongbirdModels
import SubsonicAPI

/// A heart or a follow made while the server couldn't be asked.
public struct KeptLibraryWrite: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A favorite on a song, an album or an artist.
        case song, album, artist
        /// Following an artist for new releases (allstarr).
        case follow
    }

    public var kind: Kind
    public var itemId: String
    public var isOn: Bool
    public var madeAt: Date
    /// How often the server answered this write with an error.
    public var refusals = 0

    public init(kind: Kind, itemId: String, isOn: Bool, madeAt: Date = .now) {
        self.kind = kind
        self.itemId = itemId
        self.isOn = isOn
        self.madeAt = madeAt
    }
}

/// Hearts and follows made with no server are kept on the phone, shown as done, and sent when the server answers
/// again.
/// Before this they showed "Couldn't save favorite" and were lost.
///
/// The newest write for a thing replaces an older one, so hearting and unhearting a song offline sends one request,
/// the last. They live with the saved pages in Application Support, so they outlast the app being closed.
@MainActor
public final class KeptLibraryWrites {
    public static let shared = KeptLibraryWrites()

    static let key = "kept-library-writes"

    public enum Outcome: Sendable {
        /// The server took it.
        case sent
        /// The server answered with an error (the song is gone, the sign-in doesn't allow it, or the server is in
        /// trouble just now). It is tried again the next time, three times in all, then dropped.
        case refused
        /// The server couldn't be asked: it stays for the next time.
        case kept
    }

    /// How often a write the server answers with an error is sent before it is given up.
    static let tries = 3

    private let store: SavedPageStore
    private var loaded: [UUID: [KeptLibraryWrite]] = [:]
    private var sending: Set<UUID> = []

    public init(store: SavedPageStore = .shared) {
        self.store = store
    }

    /// What is waiting for an account, oldest first.
    public func writes(for accountId: UUID) async -> [KeptLibraryWrite] {
        if let known = loaded[accountId] { return known }
        let saved = await store.page([KeptLibraryWrite].self, accountID: accountId, key: Self.key).value ?? []
        // A write kept while this was being read is newer than what the file says.
        if let known = loaded[accountId] { return known }
        loaded[accountId] = saved
        return saved
    }

    /// What a kept write says about a thing, or nil when nothing is waiting for it.
    public func kept(_ kind: KeptLibraryWrite.Kind, itemId: String, accountId: UUID) async -> Bool? {
        await writes(for: accountId).last { $0.kind == kind && $0.itemId == itemId }?.isOn
    }

    /// Keeps a write for later, in place of any older one for the same thing.
    public func keep(
        _ kind: KeptLibraryWrite.Kind, itemId: String, isOn: Bool, accountId: UUID, at date: Date = .now
    ) async {
        var writes = await writes(for: accountId)
        writes.removeAll { $0.kind == kind && $0.itemId == itemId }
        writes.append(KeptLibraryWrite(kind: kind, itemId: itemId, isOn: isOn, madeAt: date))
        loaded[accountId] = writes
        try? await store.save(writes, accountID: accountId, key: Self.key)
    }

    /// Forgets what is waiting for a thing: a write the server has just taken is newer than a kept one.
    public func forget(_ kind: KeptLibraryWrite.Kind, itemId: String, accountId: UUID) async {
        var writes = await writes(for: accountId)
        guard writes.contains(where: { $0.kind == kind && $0.itemId == itemId }) else { return }
        writes.removeAll { $0.kind == kind && $0.itemId == itemId }
        loaded[accountId] = writes
        try? await store.save(writes, accountID: accountId, key: Self.key)
    }

    /// Sends what is waiting, oldest first, and stops at the first write the server couldn't be asked for. Returns
    /// the writes given up, whose effect on screen should be undone. One pass at a time per account.
    @discardableResult
    public func send(
        accountId: UUID, using send: @MainActor (KeptLibraryWrite) async -> Outcome
    ) async -> [KeptLibraryWrite] {
        guard sending.insert(accountId).inserted else { return [] }
        defer { sending.remove(accountId) }
        var givenUp: [KeptLibraryWrite] = []
        for write in await writes(for: accountId) {
            let outcome = await send(write)
            if case .kept = outcome { break }
            // Only this very write changes: a newer one for the same thing, made while it was on its way, stays.
            var remaining = loaded[accountId] ?? []
            guard let index = remaining.firstIndex(of: write) else { continue }
            if case .refused = outcome, write.refusals + 1 < Self.tries {
                remaining[index].refusals += 1
            } else {
                if case .refused = outcome { givenUp.append(write) }
                remaining.remove(at: index)
            }
            loaded[accountId] = remaining
            try? await store.save(remaining, accountID: accountId, key: Self.key)
        }
        return givenUp
    }

    /// Whether an error means the server couldn't be asked (no network, Offline mode, no answer), as opposed to
    /// the server answering with a refusal.
    public nonisolated static func isUnreachable(_ error: any Error) -> Bool {
        var underlying = error
        while let wrapped = underlying as? ClientError { underlying = wrapped.underlyingError }
        if underlying is ServerNotReady { return true }
        if let subsonic = underlying as? SwiftSonicError {
            switch subsonic {
            case .network(let failure): underlying = failure
            // A restarting server's proxy, or one asking for patience: nothing was refused.
            case .rateLimited: return true
            case .httpError(let status, _, _): return [502, 503, 504].contains(status)
            default: return false
            }
        }
        guard let failure = underlying as? URLError else { return false }
        return [
            .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost,
            .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive, .secureConnectionFailed,
        ].contains(failure.code)
    }

    /// A send iOS or the app stopped, as when the phone locks; the client wraps it, and it is no refusal.
    private nonisolated static func isCancellation(_ error: any Error) -> Bool {
        var underlying = error
        while let wrapped = underlying as? ClientError { underlying = wrapped.underlyingError }
        if case .network(let failure)? = underlying as? SwiftSonicError { underlying = failure }
        return underlying is CancellationError || (underlying as? URLError)?.code == .cancelled
    }

    /// What became of a write the app just tried to send.
    public nonisolated static func outcome(of error: (any Error)?) -> Outcome {
        guard let error else { return .sent }
        if isCancellation(error) { return .kept }
        return isUnreachable(error) ? .kept : .refused
    }
}

/// A server that took a write's request and couldn't act on it for now: it is restarting, busy, or no longer knows
/// the sign-in. The write itself wasn't refused, so it is kept and sent again.
struct ServerNotReady: Error {
    let status: Int

    init?(status: Int) {
        guard [401, 429, 502, 503, 504].contains(status) else { return nil }
        self.status = status
    }

    /// For a read: a server between restarts, or its proxy, answers every request alike, and that says nothing about
    /// what was asked. A refused sign-in is an answer there.
    init(busy status: Int) {
        self.status = status
    }

    /// This error when `error` came with such an answer (a proxy's own page doesn't parse), else `error` itself.
    static func orOwn(_ error: ClientError) -> any Error {
        guard let status = error.response?.status.code, NetworkRetryPolicy.isTransient(status: status) else {
            return error
        }
        return ServerNotReady(busy: status)
    }
}
