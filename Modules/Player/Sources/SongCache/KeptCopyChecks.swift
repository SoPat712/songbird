import Foundation
import OSLog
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

    /// How long an answer holds, so a song on repeat isn't asked about every time.
    static let holds: Duration = .seconds(600)
    /// How long a song waits for the answer before its copy plays after all.
    static let patience: Duration = .seconds(2)

    private static let logger = Logger(subsystem: "me.joshpatra.songbird", category: "stream")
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
    /// A second and a hundredth are left for services that round.
    nonisolated static func differ(_ kept: PlayableTrack, _ now: PlayableTrack) -> Bool {
        if let before = kept.duration, let after = now.duration, before > 0, after > 0, abs(before - after) > 1 {
            return true
        }
        guard let before = kept.bitrate, let after = now.bitrate, before > 0, after > 0 else { return false }
        return abs(before - after) > max(before, after) / 100
    }

    /// Whether the server has another file than this copy. False when it doesn't say in time: then the copy plays.
    func isReplaced(_ itemId: String, copy: URL, on server: StreamSource, policy: TransportSecurityPolicy) async -> Bool
    {
        let length = length
        let answer = await withTaskGroup(of: Int64?.self) { group in
            group.addTask { try? await length(server, policy) }
            group.addTask {
                try? await Task.sleep(for: Self.patience)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
        return compare(itemId, copy: copy, with: answer)
    }

    /// The same without anyone waiting, for a copy nothing speaks against.
    func check(
        _ itemId: String, copy: URL, on server: StreamSource, policy: TransportSecurityPolicy,
        replaced: @escaping @MainActor () -> Void
    ) {
        guard running[itemId] == nil else { return }
        let length = length
        running[itemId] = Task { [weak self] in
            let answer = try? await length(server, policy)
            guard let self else { return }
            self.running[itemId] = nil
            if self.compare(itemId, copy: copy, with: answer) { replaced() }
        }
    }

    private func compare(_ itemId: String, copy: URL, with server: Int64?) -> Bool {
        guard let server, let kept = try? copy.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
        // A server whose downloads differ from what it streams would have the song fetched again at every play:
        // one new copy for each file it names is enough.
        guard server != Int64(kept), replaced[itemId] != Int(server) else {
            checked[itemId] = .now
            return false
        }
        found[itemId] = server
        Self.logger.notice(
            "song=\(itemId, privacy: .public) event=replaced-on-server kept=\(kept) server=\(server)")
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
