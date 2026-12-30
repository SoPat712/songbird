import Foundation
import SongbirdModels

enum PlayFromChoice: Hashable {
    /// The server picks, as it does for every song nobody chose for.
    case automatic
    case candidate(String)
}

/// The places a song can play from: of each service, and of the library, the copy the server puts first. Another
/// recording of the song is no choice of a place, unless it is the one the song is matched to.
struct PlayFromChoices: Equatable {
    let places: [AllstarrMatchCandidate]
    /// What the server or the listener has matched the song to. Another service can still deliver it.
    let current: AllstarrMatchCandidate?
    let isPersonal: Bool

    init(_ match: AllstarrMatch) {
        current = match.current
        isPersonal = match.authority.lowercased() == "personal" && match.current != nil
        var places: [AllstarrMatchCandidate] = []
        var all = match.candidates
        if let current = match.current, !all.contains(where: { $0.id == current.id }) { all.insert(current, at: 0) }
        for candidate in all {
            let isCurrent = candidate.id == match.current?.id
            guard isCurrent || !candidate.reasons.contains("isrc_conflict") else { continue }
            if let place = places.firstIndex(where: { Self.place($0) == Self.place(candidate) }) {
                if isCurrent { places[place] = candidate }
            } else {
                places.append(candidate)
            }
        }
        self.places = places
    }

    /// By id and not by name: an extension can carry the name of a service that is built in, and where the one fails
    /// the other may play.
    private static func place(_ candidate: AllstarrMatchCandidate) -> String {
        candidate.isExternal ? service(candidate.provider) : "library"
    }

    /// The place's name, told apart from others of the same name the way the server does it for albums.
    func name(of place: AllstarrMatchCandidate) -> String {
        let provider = place.provider
        let namesakes = places.filter {
            $0.isExternal && Self.service($0.provider) != Self.service(provider)
                && Self.plain($0.provider.name) == Self.plain(provider.name)
        }
        guard place.isExternal, !namesakes.isEmpty, !Self.isBuiltIn(provider) else { return provider.name }
        return namesakes.allSatisfy { Self.isBuiltIn($0.provider) }
            ? String(localized: "\(provider.name) (extension)", comment: "A service that an extension brings.")
            : "\(provider.name) (\(provider.id))"
    }

    /// The server's own Apple Music goes by several ids: older copies of a song still carry the older ones.
    private static func service(_ provider: AllstarrProvider) -> String {
        ["apple-download", "applemusic", "apple-music"].contains(provider.id) ? appleMusic : provider.id
    }

    private static let appleMusic = "apple-musickit"

    /// The server doesn't say which services are its own. Theirs are the ids that are the name, and Apple Music's.
    private static func isBuiltIn(_ provider: AllstarrProvider) -> Bool {
        service(provider) == appleMusic || plain(provider.id) == plain(provider.name)
    }

    private static func plain(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    var chosen: PlayFromChoice { isPersonal ? current.map { .candidate($0.id) } ?? .automatic : .automatic }
}
