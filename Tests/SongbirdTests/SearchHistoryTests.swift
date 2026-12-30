import Foundation
import PlaybackEngine
import SongbirdModels
import Testing

struct SearchHistoryTests {
    private let track = PlayableTrack(
        id: "song-1", title: "Night Drive", artist: "Paper Harbor", artistId: "artist-1",
        artists: [TrackArtist(id: "artist-1", name: "Paper Harbor"), TrackArtist(id: "artist-2", name: "Juno Reyes")],
        album: "Night Drive",
        albumId: "album-1", duration: 214)

    private func song(of entry: SearchRecent?) throws -> PlayableTrack {
        guard case .song(let song)? = entry?.hit else { throw CocoaError(.coderValueNotFound) }
        return song.track
    }

    /// The menu of a recent song leads to its artist and its album, and a queue shows its length.
    @Test func aRecentSongKeepsItsArtistAndAlbum() throws {
        let saved = SearchRecent.encode([SearchRecent(hit: .song(LibraryTrack(track: track)))])
        let entry = try #require(SearchRecent.decode(saved).first)
        #expect(!entry.lacksPlace)
        #expect(try song(of: entry) == track)
    }

    /// Entries of earlier versions have neither: they still load, and one look at the server completes them.
    @Test func anEntryOfAnEarlierVersionIsCompletedOnce() throws {
        let saved =
            #"[{"kind":"song","id":"song-1","title":"Night Drive","subtitle":"Song · Paper Harbor","storedArtist":"Paper Harbor"}]"#
        let entry = try #require(SearchRecent.decode(saved).first)
        #expect(entry.lacksPlace)
        #expect(try song(of: entry).artistId == nil)

        let placed = entry.placed(by: track)
        #expect(!placed.lacksPlace && placed.identity == entry.identity)
        #expect(try song(of: placed).albumId == "album-1")
        #expect(try song(of: placed).artistId == "artist-1")
    }

    @Test func onlySongsAreLookedUp() {
        #expect(!SearchRecent(query: "night").lacksPlace)
        #expect(!SearchRecent(hit: .artist(ArtistSummary(id: "artist-1", name: "Paper Harbor"))).lacksPlace)
    }
}
