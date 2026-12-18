import Foundation
import SongbirdModels

extension PlayerController {
    /// Plays the song, then similar songs (Jellyfin instant mix), as a new queue.
    public func startRadio(from track: PlayableTrack) {
        startRadio(itemId: track.id, title: "\(MediaTitleFormatting.song(track.title)) Radio", seed: track)
    }
    /// Plays an instant mix built from the artist.
    public func startRadio(artist: ArtistSummary) {
        startRadio(itemId: artist.id, title: "\(MediaTitleFormatting.artist(artist.name)) Radio", seed: nil)
    }
}
