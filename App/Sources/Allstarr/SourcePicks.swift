import Foundation
import Observation

/// What becomes of the listener's picks of a source. Saving one can take many seconds, as the server may have to ask a
/// service first, and the listener goes on meanwhile: to another pick, another song or another account.
@MainActor
@Observable
final class SourcePicks {
    /// What plays, and for whom.
    struct Moment: Equatable {
        var accountId: UUID?
        var songId: String?
        /// The playing song's place in the queue, which tells one play of a song from another.
        var entryId: UUID?
        var isPlaying = false
    }

    enum Step: Equatable {
        /// The pick counts from the song's next play on.
        case remember
        /// The playing song goes over to the picked source.
        case changeOver(resumes: Bool)
        /// The song starts from the picked source.
        case start
    }

    /// The song whose pick is on its way to the server.
    private(set) var saving: String?
    @ObservationIgnored private var latest: UUID?
    @ObservationIgnored private var following: Task<Void, Never>?

    /// Saves a pick and then takes the step that is right by that time. `saved` hears of every pick the server took,
    /// also when another has followed it: what the phone kept of the old source has to go either way. Only the latest
    /// pick is followed, or told when it fails.
    @discardableResult
    func pick(
        for songId: String, startsSong: Bool, now: @escaping @MainActor () -> Moment,
        save: @escaping @MainActor () async throws -> Void, failed: @escaping @MainActor () -> Void,
        saved: @escaping @MainActor (Step) -> (@MainActor () async -> Void)?
    ) -> Task<Void, Never> {
        let id = UUID()
        let before = now()
        following?.cancel()
        latest = id
        saving = songId
        // Nothing that ends the pick stops the save: the choice was made.
        return Task {
            let result: Result<Void, any Error>
            do { result = .success(try await save()) } catch { result = .failure(error) }
            let isLatest = latest == id
            if isLatest { saving = nil }
            let moment = now()
            guard moment.accountId == before.accountId else { return }
            guard case .success = result else {
                if isLatest { failed() }
                return
            }
            let step = isLatest ? Self.step(for: songId, startsSong: startsSong, from: before, to: moment) : .remember
            let follow = saved(step)
            if isLatest, let follow { following = Task { await follow() } }
        }
    }

    /// Another account has other songs: nothing picked before is shown or followed there.
    func forget() {
        latest = nil
        saving = nil
        following?.cancel()
    }

    /// A song that was to start does so only in the place of the one that played at the pick. Whoever has started
    /// another one meanwhile, or skipped, wants to hear that.
    static func step(for songId: String, startsSong: Bool, from before: Moment, to now: Moment) -> Step {
        let isSamePlay = now.entryId == before.entryId
        if now.songId == songId {
            // Paused since the pick, it stays paused.
            return .changeOver(resumes: startsSong && isSamePlay && !before.isPlaying && !now.isPlaying)
        }
        return startsSong && isSamePlay ? .start : .remember
    }
}
