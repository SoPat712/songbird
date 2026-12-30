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

    /// By the name that is shown: a server can reach one service in two ways, each with an id of its own.
    private static func place(_ candidate: AllstarrMatchCandidate) -> String {
        candidate.isExternal ? candidate.provider.name.lowercased() : "library"
    }

    var chosen: PlayFromChoice { isPersonal ? current.map { .candidate($0.id) } ?? .automatic : .automatic }
}
