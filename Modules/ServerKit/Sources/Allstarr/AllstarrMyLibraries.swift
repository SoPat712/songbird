import Foundation
import SongbirdModels

/// The listener's own choice of music libraries, kept by allstarr so that everything it picks (Autoplay, mixes, Made
/// for You) and every app follow the same one: `libraries` on `GET/PATCH /allstarr/v1/me/preferences`. Until
/// 2026-11-16, Autoplay played songs from other people's libraries, because the choice lived only on the phone and
/// covered only the phone's own lists.
public struct AllstarrMyLibraries: Decodable, Hashable, Sendable {
    /// The chosen libraries' ids; nil stands for every library the listener can open.
    public var selected: [String]?
    /// The music libraries the listener's account can open.
    public var available: [MusicLibrary]
    /// Rises each time the choice is saved from any app, "every library" included; 0 when it was never saved. Nil
    /// on a server that doesn't count yet.
    public var revision: Int?

    public init(selected: [String]?, available: [MusicLibrary], revision: Int? = nil) {
        self.selected = selected
        self.available = available
        self.revision = revision
    }

    /// The chosen libraries in the server's order; none stands for every library, as on the phone.
    public var chosen: [MusicLibrary] {
        guard let selected else { return [] }
        let ids = Set(selected.map(Self.key))
        return available.filter { ids.contains(Self.key($0.id)) }
    }

    /// Jellyfin writes the same id with and without dashes.
    static func key(_ id: String) -> String {
        id.replacingOccurrences(of: "-", with: "").lowercased()
    }
}

/// How far the phone's library choice has got to the server.
public enum MusicLibrarySyncState: String, Codable, Sendable {
    /// The phone and the server have agreed at least once; from then on the server's choice leads.
    case synced
    /// The listener changed the choice on this phone and the server hasn't taken it yet.
    case pending
}

/// What to do when the phone's library choice and the server's are compared.
public enum MusicLibrarySync: Equatable, Sendable {
    /// Send the phone's choice (nil for every library), then keep what the server answers.
    case upload([String]?)
    /// Take the server's choice.
    case adopt([MusicLibrary])
    /// Both already hold the same choice.
    case none
    /// The phone's choice names only libraries this server doesn't offer and the server holds no choice of its own:
    /// nothing is changed and the comparison is made again later, so a mismatch of ids can never clear a choice.
    case unresolved

    /// `state` is nil until the phone has compared with this server once, and `lastRevision` is the server's
    /// revision the phone last saw. A choice made on the phone before the server kept one is sent up that first
    /// time; a change the server hasn't taken yet is sent again; otherwise what the server holds, which another app
    /// may have changed, is taken.
    ///
    /// "Every library" needs care, since it is also what a server that lost the choice says (a rollback lost two
    /// minutes of writes on 2026-11-17), and widening the lists silently is the worse mistake. The revision tells
    /// them apart: saved as every library, it is above zero; a server whose revision went backwards has lost
    /// saves, and the phone's choice goes up again. Without a revision, a server holding no choice never clears the
    /// phone's.
    public static func plan(
        phone: [MusicLibrary], server: AllstarrMyLibraries, state: MusicLibrarySyncState?, lastRevision: Int? = nil
    ) -> Self {
        let offered = Set(server.available.map { AllstarrMyLibraries.key($0.id) })
        // The server refuses ids it doesn't offer, such as a library the household setting leaves out.
        let sendable = phone.map(\.id).filter { offered.contains(AllstarrMyLibraries.key($0)) }
        let chosen = server.chosen
        let agrees =
            sendable.count == phone.count
            && Set(sendable.map(AllstarrMyLibraries.key)) == Set(chosen.map { AllstarrMyLibraries.key($0.id) })
        if agrees { return .none }
        switch state {
        case .pending:
            if phone.isEmpty { return .upload(nil) }
            if !sendable.isEmpty { return .upload(sendable) }
            return server.selected == nil ? .unresolved : .adopt(chosen)
        case nil, .synced:
            let phonesChoice: Self = phone.isEmpty ? .upload(nil) : (sendable.isEmpty ? .unresolved : .upload(sendable))
            guard let revision = server.revision else {
                return server.selected != nil ? .adopt(chosen) : phonesChoice
            }
            if let lastRevision, revision < lastRevision { return phonesChoice }
            return revision > 0 || server.selected != nil ? .adopt(chosen) : phonesChoice
        }
    }
}

/// Reads and changes the listener's library choice on allstarr. Nil unless the server keeps one.
public struct AllstarrMyLibrariesClient: Sendable {
    private let client: AllstarrJSONClient

    public init?(connection: JellyfinConnection, capabilities: AllstarrCapabilities?, session: URLSession = .api) {
        guard capabilities?.supports(.myLibraries) == true else { return nil }
        client = AllstarrJSONClient(connection: connection, session: session)
    }

    /// Nil when the server can't read the listener's libraries right now.
    public func load() async throws -> AllstarrMyLibraries? {
        try await client.get("allstarr/v1/me/preferences", as: Preferences.self).libraries
    }

    /// Saves the choice (nil for every library) and returns it as the server now holds it.
    public func select(_ ids: [String]?) async throws -> AllstarrMyLibraries? {
        try await client.patch(
            "allstarr/v1/me/preferences", body: Change(libraries: .init(selected: ids)), as: Preferences.self
        ).libraries
    }

    private struct Preferences: Decodable, Sendable {
        let libraries: AllstarrMyLibraries?
    }

    struct Change: Encodable, Sendable {
        struct Libraries: Encodable, Sendable {
            let selected: [String]?

            enum CodingKeys: String, CodingKey { case selected }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                // An explicit null stands for every library; a missing key would leave the choice as it is.
                try container.encode(selected, forKey: .selected)
            }
        }

        let libraries: Libraries
    }
}
