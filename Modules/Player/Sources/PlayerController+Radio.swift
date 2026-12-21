import Foundation
import SongbirdModels

extension PlayerController {
    /// Plays the song, then similar songs (Jellyfin instant mix), as a new queue.
    public func startRadio(from track: PlayableTrack) {
        startRadio(itemId: track.id, title: "\(MediaTitleFormatting.song(track.title)) Radio", seed: track)
    }
    /// Plays an instant mix built from the artist.
    public func startRadio(artist: ArtistSummary) {
        startRadio(
            itemId: artist.id, title: "\(MediaTitleFormatting.artist(artist.name)) Radio", seed: nil, fromArtist: true)
    }
    /// Plays songs like the album's, without the album: a mix from its first song, which every server can make one
    /// from (a Subsonic server has no mix for an album).
    public func startRadio(albumTitle: String, firstSong: PlayableTrack) {
        startRadio(itemId: firstSong.id, title: "\(MediaTitleFormatting.album(albumTitle)) Radio", seed: nil)
    }
}
