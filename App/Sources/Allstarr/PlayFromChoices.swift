import Foundation
import SongbirdModels

enum PlayFromChoice: Hashable {
    /// The server picks, as it does for every song nobody chose for.
    case automatic
    case candidate(String)
}

/// What the server has said of a song's places, and whether it is being asked.
struct PlayFromOffer {
    private(set) var match: AllstarrMatch?
    /// The question on its way to the server.
    private(set) var request: UUID?
    private(set) var hasFailed = false
    /// The services the song was heard from since its list opened. The one it is heard from now can change while the
    /// list shows, and no row goes away under the listener's finger.
    private(set) var heard: Set<String> = []
    private var answeredAt: ContinuousClock.Instant?

    var choices: PlayFromChoices? { match.map { PlayFromChoices($0, heard: heard) } }
    var isLoading: Bool { request != nil }

    /// Whether a list that opens asks the server. Rows that trade places as the answer comes in can count as a list
    /// opening again: with an answer that names no places, that would ask for ever.
    func canAsk(isRetry: Bool = false, now: ContinuousClock.Instant = .now) -> Bool {
        guard !isLoading else { return false }
        guard !isRetry, let answeredAt else { return true }
        return answeredAt.duration(to: now) >= .seconds(1)
    }

    /// A list opens and asks. What the song was heard from in an earlier one doesn't count anymore.
    mutating func ask(_ request: UUID, heardFrom service: String? = nil) {
        self.request = request
        hasFailed = false
        heard = []
        hear(service)
    }

    mutating func hear(_ service: String?) {
        guard let service else { return }
        heard.insert(PlayFromChoices.service(service))
    }

    /// Nil for a song the server knows nowhere else.
    mutating func answer(_ match: AllstarrMatch?, now: ContinuousClock.Instant = .now) {
        request = nil
        answeredAt = now
        self.match = match
    }

    /// The places it named before stay.
    mutating func fail(now: ContinuousClock.Instant = .now) {
        request = nil
        answeredAt = now
        hasFailed = match == nil
    }
}

/// The places a song can play from: of each service, and of the library, the copy the server puts first. Another
/// recording of the song is no choice of a place, unless it is the one the song is matched to or its service is the one
/// that is heard: a list without that one looks broken.
struct PlayFromChoices: Equatable {
    let places: [AllstarrMatchCandidate]
    /// What the server or the listener has matched the song to. Another service can still deliver it.
    let current: AllstarrMatchCandidate?
    let isPersonal: Bool

    /// `heard` names the services the song is heard from, as `service(_:)` spells them.
    init(_ match: AllstarrMatch, heard: Set<String> = []) {
        current = match.current
        isPersonal = match.authority.lowercased() == "personal" && match.current != nil
        var places: [AllstarrMatchCandidate] = []
        var all = match.candidates
        if let current = match.current, !all.contains(where: { $0.id == current.id }) { all.insert(current, at: 0) }
        // A service that is heard and has this very recording too is listed with that one.
        let isOther = { (candidate: AllstarrMatchCandidate) in
            candidate.id != match.current?.id && candidate.reasons.contains("isrc_conflict")
        }
        let named = Set(all.filter { !isOther($0) }.map(Self.place))
        for candidate in all {
            let place = Self.place(candidate)
            guard !isOther(candidate) || (heard.contains(place) && !named.contains(place)) else { continue }
            if let listed = places.firstIndex(where: { Self.place($0) == place }) {
                if candidate.id == match.current?.id { places[listed] = candidate }
            } else {
                places.append(candidate)
            }
        }
        self.places = places
    }

    /// By id and not by name: an extension can carry the name of a service that is built in, and where the one fails
    /// the other may play.
    private static func place(_ candidate: AllstarrMatchCandidate) -> String {
        candidate.isExternal ? service(candidate.provider.id) : "library"
    }

    /// The place's name, told apart from others of the same name the way the server does it for albums.
    func name(of place: AllstarrMatchCandidate) -> String {
        let provider = place.provider
        let namesakes = places.filter {
            $0.isExternal && Self.service($0.provider.id) != Self.service(provider.id)
                && Self.plain($0.provider.name) == Self.plain(provider.name)
        }
        guard place.isExternal, !namesakes.isEmpty, !Self.isBuiltIn(provider) else { return provider.name }
        return namesakes.allSatisfy { Self.isBuiltIn($0.provider) }
            ? String(localized: "\(provider.name) (extension)", comment: "A service that an extension brings.")
            : "\(provider.name) (\(provider.id))"
    }

    /// The server's own Apple Music goes by several ids: older copies of a song still carry the older ones.
    static func service(_ id: String) -> String {
        ["apple-download", "applemusic", "apple-music"].contains(id) ? appleMusic : id
    }

    private static let appleMusic = "apple-musickit"

    /// The server doesn't say which services are its own. Theirs are the ids that are the name, and Apple Music's.
    private static func isBuiltIn(_ provider: AllstarrProvider) -> Bool {
        service(provider.id) == appleMusic || plain(provider.id) == plain(provider.name)
    }

    private static func plain(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Nil for the choice that leaves it to the server.
    func place(of choice: PlayFromChoice) -> AllstarrMatchCandidate? {
        guard case .candidate(let id) = choice else { return nil }
        return places.first { $0.id == id }
    }

    /// A choice from an older list in this one, whose copy of the song at that service can be another.
    func same(as choice: PlayFromChoice, from older: PlayFromChoices) -> PlayFromChoice? {
        guard let wanted = older.place(of: choice) else { return choice == .automatic ? .automatic : nil }
        return places.first { Self.place($0) == Self.place(wanted) }.map { .candidate($0.id) }
    }

    /// What a list ticks: the listener's choice, unless the song is heard from another service (`service`, nil while
    /// nobody knows), as after the chosen one was busy. A tick at that one said that it plays. Nil for a song that is
    /// heard from a service the list doesn't have.
    func ticked(heardFrom service: String?) -> PlayFromChoice? {
        guard isPersonal, let current, current.isExternal, let service,
            Self.service(current.provider.id) != Self.service(service)
        else { return chosen }
        return places.first { Self.service($0.provider.id) == Self.service(service) }.map { .candidate($0.id) }
    }

    /// What the server has saved.
    var chosen: PlayFromChoice { isPersonal ? current.map { .candidate($0.id) } ?? .automatic : .automatic }
}
