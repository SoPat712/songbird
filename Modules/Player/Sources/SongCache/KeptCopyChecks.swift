import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels

/// A song's file on this iPhone, from an earlier play or a download.
struct KeptCopy: Sendable {
    let file: URL
    /// The server's own file, not a smaller one the server made of it.
    let isOriginal: Bool
    /// What the server said of the song when the file was kept.
    let details: PlayableTrack?
}

/// Finds copies on this iPhone of a file that is another one on the server now.
///
/// A better copy put in a song's place in the library keeps the song's id, and copies are found by that id: the old
/// file played on under the new one's details for as long as it stayed on the iPhone. The server's file is told by
/// its length, which one byte of it brings along.
@MainActor
final class KeptCopyChecks {
    /// The length of the server's file.
    typealias Length = @Sendable (StreamSource, TransportSecurityPolicy) async throws -> Int64
    /// Where the server has the song's own file. Some servers are asked for that as well.
    typealias Server = @Sendable () async throws -> StreamSource

    /// How long an answer holds, so a song on repeat isn't asked about every time.
    static let holds: Duration = .seconds(600)
    /// How long a song waits for the answer before its copy plays after all.
    static let patience: Duration = .seconds(2)

    private static let logger = AppLog("stream")
    private static let replacedKey = "replacedCopies"
    private let length: Length
    private let defaults: UserDefaults
    /// The server's length for songs whose copy was found to be another file and still has to go.
    private var found: [String: Int64] = [:]
    private var checked: [String: ContinuousClock.Instant] = [:]
    private var running: [String: Task<Void, Never>] = [:]

    init(length: @escaping Length = KeptCopyChecks.askServer, defaults: UserDefaults = .standard) {
        self.length = length
        self.defaults = defaults
    }

    /// The checks under way beside playback, which tests can await.
    var tasks: [Task<Void, Never>] { Array(running.values) }

    /// Whether the song was compared a moment ago and its copy was the server's file.
    func isSettled(_ itemId: String, now: ContinuousClock.Instant = .now) -> Bool {
        checked[itemId].map { now < $0 + Self.holds } ?? false
    }

    /// The server speaks of another file than the one kept: it lasts longer or shorter, or holds more or less.
    /// A second and a hundredth are left for services that round. A smaller copy can't be held against the server's
    /// file afterwards, so only a clearly better file speaks against it: two pages can name a song's bitrate a little
    /// differently.
    nonisolated static func differ(_ kept: PlayableTrack, _ now: PlayableTrack, isOriginal: Bool = true) -> Bool {
        if let before = kept.duration, let after = now.duration, before > 0, after > 0, abs(before - after) > 1 {
            return true
        }
        guard let before = kept.bitrate, let after = now.bitrate, before > 0, after > 0 else { return false }
        return isOriginal ? abs(before - after) > max(before, after) / 100 : after - before > before / 4
    }

    /// Whether the server has another file than the one this copy came from, for a song whose details differ. False
    /// when it doesn't say in time: then the copy plays.
    func isReplaced(
        _ itemId: String, copy: KeptCopy, on server: @escaping Server, policy: TransportSecurityPolicy
    ) async -> Bool {
        let length = length
        // Asked beside the wait and not inside it: the answer to where the file is can't always be called off, and the
        // song would have waited for that.
        let (answers, answer) = AsyncStream<Int64?>.makeStream()
        let asking = Task {
            answer.yield(try? await Self.ask(server, policy, length: length))
            answer.finish()
        }
        let waiting = Task {
            try? await Task.sleep(for: Self.patience)
            answer.finish()
        }
        defer {
            asking.cancel()
            waiting.cancel()
        }
        for await length in answers { return compare(itemId, copy: copy, with: length) }
        return false
    }

    private nonisolated static func ask(
        _ server: Server, _ policy: TransportSecurityPolicy, length: Length
    ) async throws -> Int64? {
        let source = try await server()
        guard case .file = source else { return nil }
        return try await length(source, policy)
    }

    /// The same without anyone waiting, for a copy nothing speaks against.
    func check(
        _ itemId: String, copy: KeptCopy, on server: @escaping Server, policy: TransportSecurityPolicy,
        replaced: @escaping @MainActor () -> Void
    ) {
        guard running[itemId] == nil else { return }
        let length = length
        running[itemId] = Task { [weak self] in
            let answer = try? await Self.ask(server, policy, length: length)
            guard let self else { return }
            self.running[itemId] = nil
            if self.compare(itemId, copy: copy, with: answer) { replaced() }
        }
    }

    private func compare(_ itemId: String, copy: KeptCopy, with server: Int64?) -> Bool {
        guard let server, let kept = try? copy.file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            return false
        }
        // A server whose downloads differ from what it streams would have the song fetched again at every play, and so
        // would two pages that don't agree about a song kept smaller: one new copy for each file it names is enough.
        guard !copy.isOriginal || server != Int64(kept), replaced[itemId] != Int(server) else {
            checked[itemId] = .now
            return false
        }
        found[itemId] = server
        Self.logger.notice(
            "song=\(itemId) event=replaced-on-server kept=\(kept) server=\(server)")
        return true
    }

    /// The song's old copies are gone.
    func didReplace(_ itemId: String) {
        guard let server = found.removeValue(forKey: itemId) else { return }
        var replaced = replaced
        if replaced.count >= 500 { replaced.removeAll() }
        replaced[itemId] = Int(server)
        defaults.set(replaced, forKey: Self.replacedKey)
    }

    private var replaced: [String: Int] { defaults.dictionary(forKey: Self.replacedKey) as? [String: Int] ?? [:] }

    nonisolated static let askServer: Length = { source, policy in
        try await StreamHeads.fetch(url: source.url, headers: source.headers, count: 1) { try policy.validate($0) }
            .length
    }
}
