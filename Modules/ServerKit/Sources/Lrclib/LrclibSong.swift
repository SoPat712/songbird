import Foundation
import SongbirdModels

/// A song to look for on LRCLIB (https://lrclib.net). The account and the item only say where its lyrics are kept on this
/// device; what is sent is the title, the artist, the album and the length.
public struct LrclibSong: Hashable, Sendable {
    let accountID: UUID
    let itemID: String
    let title: String
    let artist: String
    let album: String?
    /// In whole seconds. Without it LRCLIB may answer with any edit, whose times are then not used.
    let length: Int?

    /// The lengths LRCLIB takes. A mix or an audiobook has no lyrics there either.
    private static let lengths = 1...3_600

    /// Nil for a song LRCLIB can't be asked about: one without a title or an artist, or longer than it takes.
    public init?(_ track: PlayableTrack, accountID: UUID) {
        func words(_ text: String?) -> String? {
            let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        guard let title = words(track.title), let artist = words(track.artist) else { return nil }
        let length = track.duration.flatMap { $0.isFinite && $0 > 0 && $0 < 1e6 ? Int($0.rounded()) : nil }
        if let length, !Self.lengths.contains(length) { return nil }
        self.accountID = accountID
        itemID = track.id
        self.title = title
        self.artist = artist
        album = words(track.album)
        self.length = length
    }

    /// Names what is kept for the song. By its words rather than its id, so a song whose tags were put right on the server
    /// is looked for again, and two copies of one song share an answer.
    var key: String {
        ["lrclib", title, artist, album ?? "", length.map(String.init) ?? ""].joined(separator: "\u{1F}")
    }
}
