import Foundation
import SongbirdModels

/// The songs a playlist holds, to tell whether one found elsewhere is among them.
struct PlaylistSongSet: Equatable, Sendable {
    private struct Version: Equatable {
        let id: String
        let title: String
        let duration: TimeInterval?
    }

    private var ids: Set<String> = []
    private var versions: [String: [Version]] = [:]

    init(_ songs: [PlayableTrack] = []) {
        for song in songs { insert(song) }
    }

    var isEmpty: Bool { ids.isEmpty }

    mutating func insert(_ song: PlayableTrack) {
        guard ids.insert(song.id).inserted else { return }
        versions[Self.name(of: song), default: []].append(
            Version(id: song.id, title: song.title, duration: song.duration))
    }

    /// Whether this very song is in the list. A streamed one is known under several ids, the service's and the server's,
    /// so there the same name and length count too. Two files on the listener's server stay two songs.
    func holds(_ song: PlayableTrack) -> Bool {
        if ids.contains(song.id) { return true }
        return versions[Self.name(of: song)]?.contains { version in
            (Self.isStreamed(song.id) || Self.isStreamed(version.id))
                && Self.isSameRecording(song, version)
        } ?? false
    }

    /// Whether the list has the song in any version, a remaster or another album's copy included.
    func hasVersion(of song: PlayableTrack) -> Bool {
        ids.contains(song.id) || versions[Self.name(of: song)] != nil
    }

    private static func isStreamed(_ id: String) -> Bool { id.hasPrefix("ext-") }

    private static func isSameRecording(_ song: PlayableTrack, _ version: Version) -> Bool {
        guard let one = song.duration, let other = version.duration else {
            return folded(song.title) == folded(version.title)
        }
        return abs(one - other) <= 2
    }

    /// The title without what stands in brackets or after a dash ("- 2012 Remaster", "(feat. …)"), with the first artist.
    private static func name(of song: PlayableTrack) -> String {
        var title = song.title
        if let end = title.range(of: " - ") { title = String(title[..<end.lowerBound]) }
        if let end = title.firstIndex(where: { $0 == "(" || $0 == "[" }), end != title.startIndex {
            title = String(title[..<end])
        }
        return folded(title) + "\n" + artist(of: song)
    }

    static func artist(of song: PlayableTrack) -> String {
        let artist = song.artists?.first?.name ?? song.artist
        return folded(String(artist.prefix { $0 != "," && $0 != ";" }))
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespaces)
    }
}
