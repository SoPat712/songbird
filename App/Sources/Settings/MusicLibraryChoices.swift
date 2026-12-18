import Foundation
import SongbirdModels

/// The choices Settings and the one-time question offer: every music library, or any of them.
/// No library chosen stands for every music library.
enum MusicLibraryChoices {
    /// What the choice covers: "All music libraries", a library's name, both names for two, or how many.
    static func name(_ libraries: [MusicLibrary]) -> String {
        switch libraries.count {
        case 0: String(localized: "All music libraries")
        case 1: libraries[0].name
        case 2: String(localized: "\(libraries[0].name) + \(libraries[1].name)", comment: "Two chosen music libraries.")
        default: String(AttributedString(localized: "^[\(libraries.count) library](inflect: true)").characters)
        }
    }

    /// The footnote under the choices, saying which libraries the lists come from. Where allstarr keeps the choice
    /// (`serverKeeps`), what it picks follows it too, in every app.
    static func footnote(_ libraries: [MusicLibrary], serverKeeps: Bool = false) -> String {
        let lists: String
        if libraries.isEmpty {
            lists = String(
                localized: "Home, Library, Search and Shuffle show every music library. Playlists keep every song.")
        } else {
            let names = libraries.map(\.name).formatted(.list(type: .and))
            lists = String(
                localized: "Home, Library, Search and Shuffle show only \(names). Playlists keep every song.")
        }
        guard serverKeeps else { return lists }
        return lists + " " + String(localized: "Autoplay and Made for You use the same choice, in every app.")
    }

    /// The server's music libraries, keeping chosen ones the list couldn't load.
    static func libraries(_ libraries: [MusicLibrary], keeping chosen: [MusicLibrary]) -> [MusicLibrary] {
        chosen.filter { library in !libraries.contains { $0.id == library.id } } + libraries
    }

    /// The choice after tapping a row. "All music libraries" (nil) clears the others; a library turns on or
    /// off, keeping the order they're listed in, and turning off the last one goes back to every library.
    static func choosing(_ library: MusicLibrary?, in chosen: [MusicLibrary], listed: [MusicLibrary]) -> [MusicLibrary]
    {
        guard let library else { return [] }
        var ids = Set(chosen.map(\.id))
        if ids.remove(library.id) == nil { ids.insert(library.id) }
        var seen: Set<String> = []
        return (listed + chosen + [library]).filter { ids.contains($0.id) && seen.insert($0.id).inserted }
    }
}
