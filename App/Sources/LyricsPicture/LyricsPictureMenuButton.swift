import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// "Lyrics as a Picture" in a song's menu, there only for a song that is known to have lyrics.
struct LyricsPictureMenuButton: View {
    let song: LibraryTrack
    let present: @MainActor (SongMenuPresentation) -> Void
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?

    private var hasLyrics: Bool {
        guard accounts.musicFeatures.showsLyrics else { return false }
        // A Subsonic server doesn't say which songs have lyrics, so there only the playing one is known.
        if player.currentTrack?.id == song.id, PlayingLyrics.current?.lyrics != nil { return true }
        return factsStore?.facts(for: song.id)?.lyrics.available == true || song.hasLyrics
    }

    var body: some View {
        if hasLyrics {
            Button {
                present(.lyricsPicture)
            } label: {
                Label("Lyrics as a Picture", systemImage: "quote.bubble")
            }
        }
    }
}
