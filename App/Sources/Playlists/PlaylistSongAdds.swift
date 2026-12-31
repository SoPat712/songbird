import Foundation
import Observation
import SongbirdModels

/// What the round button of a song's row shows for the playlist it adds to.
enum PlaylistAddMark: Equatable, Sendable {
    case canAdd
    /// Added here, so another tap takes it out again.
    case added
    /// It was in the playlist before, at a place and with a date of its own: only the playlist's page takes it out.
    case alreadyThere
    case addFailed
    case removeFailed

    var isIn: Bool { self == .added || self == .alreadyThere || self == .removeFailed }
    var hasFailed: Bool { self == .addFailed || self == .removeFailed }
}

/// Puts songs into one playlist, and takes them out again, as fast as they are tapped. The server gets one change after
/// another in the order of the taps: sent side by side, the songs could end up in another order.
@MainActor
@Observable
final class PlaylistSongAdds {
    struct Server {
        /// Whether the playlist had the song before it was tapped here. Asked once a song, before it is added; when that
        /// can't be told, the song isn't added.
        var had: @MainActor (LibraryTrack) async throws -> Bool = { _ in false }
        var add: @MainActor (LibraryTrack) async throws -> Void
        var takeOut: @MainActor (LibraryTrack) async throws -> Void
        /// Whether the playlist has the song. Asked before a change that failed is sent again: when only the answer was
        /// lost, adding once more would list the song twice.
        var holds: @MainActor (LibraryTrack) async throws -> Bool
    }

    private enum Place {
        case inside
        case outside
        /// After a change that failed: the server may have made it all the same.
        case unknown
    }

    private struct Pick {
        let song: LibraryTrack
        var isWanted = false
        var place = Place.outside
        /// The playlist didn't have it before.
        var isNew = false
        var hasFailed = false

        var needsChange: Bool { place != (isWanted ? .inside : .outside) }
    }

    private var picks: [String: Pick] = [:]
    /// Songs the server has taken, in that order; one taken out again is gone from it.
    private(set) var confirmed: [String] = []
    @ObservationIgnored private var waiting: [String] = []
    @ObservationIgnored private var sending: String?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private let server: Server
    /// Nothing is left to send: whether the playlist may have changed, and the songs of this round that failed.
    @ObservationIgnored var finished: @MainActor (_ hasChanged: Bool, _ failed: Set<String>) -> Void = { _, _ in }

    init(server: Server) {
        self.server = server
    }

    /// Nil for a song nobody tapped.
    func mark(for songID: String) -> PlaylistAddMark? {
        guard let pick = picks[songID] else { return nil }
        if pick.hasFailed { return pick.isWanted ? .addFailed : .removeFailed }
        return pick.isWanted ? .added : .canAdd
    }

    /// Adds the song, or takes it back; after a failure, tries the same again.
    func tap(_ song: LibraryTrack) {
        var pick = picks[song.id] ?? Pick(song: song)
        if pick.hasFailed { pick.hasFailed = false } else { pick.isWanted.toggle() }
        picks[song.id] = pick
        // The last tap decides the song's place among the ones still waiting.
        waiting.removeAll { $0 == song.id }
        if pick.needsChange || sending == song.id { waiting.append(song.id) }
        guard worker == nil, !waiting.isEmpty else { return }
        worker = Task { await sendAll() }
    }

    /// The playlist lost these songs elsewhere, so they can be added again. One that is still being sent stays.
    func forget(_ gone: PlaylistSongSet) {
        for (id, pick) in picks
        where pick.place == .inside && pick.isWanted && sending != id && !waiting.contains(id)
            && gone.holds(pick.song.track)
        {
            picks[id] = nil
            confirmed.removeAll { $0 == id }
        }
    }

    var isSending: Bool { worker != nil }

    /// Returns once everything tapped so far has been sent.
    func settle() async { await worker?.value }

    private func sendAll() async {
        var hasChanged = false
        var failed: Set<String> = []
        while !waiting.isEmpty {
            let id = waiting.removeFirst()
            guard let pick = picks[id], pick.needsChange else { continue }
            sending = id
            failed.remove(id)
            do {
                if try await send(pick) { hasChanged = true }
            } catch {
                if picks[id]?.place == .unknown { hasChanged = true }
                // Tapped again meanwhile, the song is already waiting for its other turn.
                if !waiting.contains(id) {
                    picks[id]?.hasFailed = true
                    failed.insert(id)
                }
            }
            sending = nil
        }
        worker = nil
        finished(hasChanged, failed)
    }

    /// False when nothing had to be changed on the server.
    private func send(_ pick: Pick) async throws -> Bool {
        let id = pick.song.id
        if pick.isWanted, !pick.isNew {
            if try await server.had(pick.song) {
                // It keeps its old place, and a tap still waiting mustn't take it out.
                picks[id] = nil
                waiting.removeAll { $0 == id }
                return false
            }
            picks[id]?.isNew = true
            // Taken back while that was asked.
            guard picks[id]?.isWanted == true else { return false }
        }
        if pick.place == .unknown, try await server.holds(pick.song) == pick.isWanted {
            note(id, isIn: pick.isWanted)
            return false
        }
        // Until the answer is there.
        picks[id]?.place = .unknown
        if pick.isWanted {
            try await server.add(pick.song)
        } else {
            try await server.takeOut(pick.song)
        }
        note(id, isIn: pick.isWanted)
        return true
    }

    private func note(_ id: String, isIn: Bool) {
        picks[id]?.place = isIn ? .inside : .outside
        confirmed.removeAll { $0 == id }
        if isIn { confirmed.append(id) }
    }
}
