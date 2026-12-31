import Foundation
import SongbirdModels

/// A genre as a chip offers it. Its spellings share one ("Hip-Hop", "hip hop"), under the name most songs have.
struct SongGenre: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

/// The genres of a list's songs, those of the most songs first.
struct GenreCounts: Equatable, Sendable {
    private(set) var genres: [SongGenre] = []
    /// The genres of each song that has any, by the song's id.
    private(set) var bySong: [String: Set<SongGenre.ID>] = [:]
    /// Whether choosing one leaves something out: there are two at least, and no single one that nearly all songs have.
    private(set) var areWorthChoosing = false

    /// The share of a list's songs from which its first genre is the whole list's.
    private static let nearlyAll = 0.9

    init() {}

    init(_ songs: [LibraryTrack]) {
        // Most songs of a list repeat a few tags.
        var read: [String: [(id: String, name: String)]] = [:]
        var counts: [String: Int] = [:]
        var names: [String: [String: Int]] = [:]
        for song in songs {
            var ids: Set<String> = []
            for tag in song.genres {
                let parts = read[tag] ?? Self.parts(of: tag)
                read[tag] = parts
                for part in parts where ids.insert(part.id).inserted {
                    counts[part.id, default: 0] += 1
                    names[part.id, default: [:]][part.name, default: 0] += 1
                }
            }
            if !ids.isEmpty { bySong[song.id] = ids }
        }
        genres = counts.map { id, _ in
            let name = names[id]?.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? id
            return SongGenre(id: id, name: name)
        }
        .sorted {
            let (first, second) = (counts[$0.id] ?? 0, counts[$1.id] ?? 0)
            return first == second ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : first > second
        }
        let most = genres.first.flatMap { counts[$0.id] } ?? 0
        areWorthChoosing = genres.count > 1 && Double(most) < Double(songs.count) * Self.nearlyAll
    }

    /// The genres in one tag, which may be a list: "Pop; Dance", "Hip-Hop/Rap", "Folk, World, & Country".
    private static func parts(of tag: String) -> [(id: String, name: String)] {
        // Apple's name for one genre, and not two. It can stand in a list too.
        let list = tag.replacingOccurrences(
            of: #"singer\s*/\s*songwriter"#, with: "Singer-Songwriter", options: [.regularExpression, .caseInsensitive])
        return list.components(separatedBy: separators).compactMap { part in
            let part = part.trimmingCharacters(in: ampersandAndSpaces)
            guard let name = MediaTitleFormatting.shownGenre(part) else { return nil }
            let id = id(of: name)
            return id.isEmpty ? nil : (id, name)
        }
    }

    private static let separators = CharacterSet(charactersIn: ";,/|\\\0")
    private static let ampersandAndSpaces = CharacterSet(charactersIn: "&").union(.whitespacesAndNewlines)

    /// The same for the spellings of one genre: "Hip-Hop" and "hip hop", "R&B" and "RnB", "Drum and Bass" and
    /// "Drum & Bass". Genres that are only alike stay apart.
    private static func id(of name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .replacingOccurrences(of: "&", with: " n ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0 == "and" ? "n" : $0 }
            .joined()
    }
}

/// Narrows a list down to the genres chosen among its songs: which chips stand over it, and which songs stay.
struct GenreFilter: Equatable, Sendable {
    /// The genres to choose from; empty where a choice would change nothing.
    private(set) var chips: [SongGenre] = []
    private(set) var chosen: Set<SongGenre.ID> = []
    private var counts = GenreCounts()

    static let mostChips = 12

    var isOn: Bool { !chosen.isEmpty }

    /// Takes the genres of the list's songs as they are now. A chosen one that no song has any more is let go. With
    /// `keepsRow` chips neither appear nor go away as a whole.
    mutating func take(_ counts: GenreCounts, keepsRow: Bool = false) {
        self.counts = counts
        chosen.formIntersection(counts.genres.map(\.id))
        if keepsRow, !isOn, counts.areWorthChoosing == chips.isEmpty { return }
        arrangeChips()
    }

    mutating func toggle(_ id: SongGenre.ID) {
        guard chips.contains(where: { $0.id == id }) else { return }
        if chosen.remove(id) == nil { chosen.insert(id) }
        arrangeChips()
    }

    mutating func showAll() {
        chosen = []
        arrangeChips()
    }

    /// Whether the song is in one of the chosen genres; every song is while none is chosen.
    func shows(_ song: LibraryTrack) -> Bool {
        !isOn || counts.bySong[song.id].map { !$0.isDisjoint(with: chosen) } == true
    }

    /// The list's name with the chosen genres after it: what a queue of these songs and a playlist made of them are
    /// called.
    func title(of list: String) -> String {
        guard isOn else { return list }
        return "\(list) · \(chips.filter { chosen.contains($0.id) }.map(\.name).joined(separator: ", "))"
    }

    private mutating func arrangeChips() {
        guard isOn else {
            chips = counts.areWorthChoosing ? Array(counts.genres.prefix(Self.mostChips)) : []
            return
        }
        // While one is chosen the chips keep their places: the rest of a long list, arriving just then, would move
        // them from under the finger.
        let known = Dictionary(uniqueKeysWithValues: counts.genres.map { ($0.id, $0) })
        let kept = chips.compactMap { known[$0.id] }
        let others = counts.genres.filter { genre in !kept.contains { $0.id == genre.id } }
        chips = kept + others.prefix(max(0, Self.mostChips - kept.count))
    }
}
