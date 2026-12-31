import Foundation
import Observation

/// Which songs are favorites, for the places that work without the phone's screens: the car, the Watch and Siri. Each
/// had answers of its own, so with Songbird started by the car a star set by Siri or from the Watch didn't change the
/// one in the car. The phone's screens have `ItemFactsStore`, whose answer goes first where there is one.
@MainActor
@Observable
final class SongFavoriteMemory {
    static let shared = SongFavoriteMemory()

    /// Two people of one server share its song ids, not their favorites.
    private var accountID: UUID?
    private var known: [String: Bool] = [:]
    /// How many times a song was made a favorite or taken off here. A count of them the server gave earlier is old then.
    @ObservationIgnored private(set) var changes = 0
    @ObservationIgnored private let limit: Int

    init(limit: Int = 200) {
        self.limit = limit
    }

    /// The account's songs by id; one that nobody has asked or said anything about isn't here.
    func songs(of accountID: UUID?) -> [String: Bool] {
        guard let accountID, accountID == self.accountID else { return [:] }
        return known
    }

    /// Notes what the listener has just chosen, where `note` is for what a server said.
    func noteChange(_ isFavorite: Bool, songID: String, accountID: UUID) {
        note(isFavorite, songID: songID, accountID: accountID)
        changes += 1
    }

    func note(_ isFavorite: Bool, songID: String, accountID: UUID) {
        if self.accountID != accountID {
            self.accountID = accountID
            known = [:]
        }
        guard known[songID] != isFavorite else { return }
        if known.count >= limit, known[songID] == nil { known = [:] }
        known[songID] = isFavorite
    }
}
