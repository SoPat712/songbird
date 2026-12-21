import AppIntents
import Foundation
import Player
import ServerKit
import SongbirdModels

/// Whether a shortcut favorites the playing song or takes it out of Favorites.
enum FavoriteChange: String, AppEnum {
    case favorite, unfavorite

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Favorite"
    static var caseDisplayRepresentations: [FavoriteChange: DisplayRepresentation] {
        [
            .favorite: "Favorite",
            .unfavorite: "Unfavorite",
        ]
    }
}

/// Sets the playing song's favorite as Now Playing's star and the lock screen's button do. A set value rather than a
/// toggle, because a shortcut runs without showing the star and can't tell which way a toggle would go.
struct FavoriteCurrentSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Favorite the current song in Songbird"
    static let description = IntentDescription("Favorite or unfavorite the song that's playing.")

    @Parameter(title: "Favorite", default: .favorite) var change: FavoriteChange

    static var parameterSummary: some ParameterSummary { Summary("\(\.$change) the current song") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let runtime = SongbirdIntentRuntime.shared
        let (accounts, player) = try await runtime.ready()
        await player.waitForQueueRestoration()
        guard let track = player.currentTrack, let accountID = accounts.currentAccountId else {
            throw PlaybackIntentError.nothingPlaying
        }
        let favorite = change == .favorite
        let source = LibrarySourceID(accountID: accountID, musicConnection: accounts.currentMusicConnection)
        do {
            // Offline this keeps the favorite on the phone and sends it when the server answers again.
            try await SongFavorites.setFavorite(
                favorite, for: track, source: source, accounts: accounts, factsStore: runtime.itemFacts)
        } catch is CancellationError {
            throw PlaybackIntentError.changedAccount
        } catch {
            throw PlaybackIntentError.favoriteRefused
        }
        // Run in the background, the app's views don't update, so the lock screen's button is told directly. It
        // shows only while there's a server to save to.
        if player.currentTrack?.id == track.id, accounts.currentMusicConnection != nil {
            player.setRemoteLoved(favorite)
        }
        let song = MediaTitleFormatting.song(track.title)
        if favorite { return .result(dialog: "Favorited \(song).") }
        return .result(dialog: "Unfavorited \(song).")
    }
}

struct PlayFavoritesIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Shuffle my favorites in Songbird"
    static let description = IntentDescription("Shuffle the songs you've favorited.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await SongbirdIntentRuntime.shared.shuffleFavorites()
        return .result()
    }
}
