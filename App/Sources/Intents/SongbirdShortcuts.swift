import AppIntents

struct SongbirdShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayPlaylistIntent(),
            phrases: [
                "Play \(\.$playlist) in \(.applicationName)"
            ], shortTitle: "Play Playlist", systemImageName: "music.note.list")
        AppShortcut(
            intent: ShuffleLibraryIntent(),
            phrases: [
                "Shuffle my library in \(.applicationName)"
            ], shortTitle: "Shuffle Library", systemImageName: "shuffle")
        AppShortcut(
            intent: PauseSongbirdIntent(),
            phrases: [
                "Pause \(.applicationName)"
            ], shortTitle: "Pause", systemImageName: "pause.fill")
        AppShortcut(
            intent: NextSongIntent(),
            phrases: [
                "Next song in \(.applicationName)"
            ], shortTitle: "Next Song", systemImageName: "forward.end.fill")
        AppShortcut(
            intent: WhatsPlayingIntent(),
            phrases: [
                "What's playing in \(.applicationName)"
            ], shortTitle: "What's Playing", systemImageName: "waveform")
        AppShortcut(
            intent: PlayFavoritesIntent(),
            phrases: [
                "Shuffle my favorites in \(.applicationName)",
                "Play my favorites in \(.applicationName)",
            ], shortTitle: "Shuffle Favorites", systemImageName: "star.fill")
        AppShortcut(
            intent: FavoriteCurrentSongIntent(),
            phrases: [
                "\(\.$change) this song in \(.applicationName)",
                "Favorite the current song in \(.applicationName)",
            ], shortTitle: "Favorite Song", systemImageName: "star")
        AppShortcut(
            intent: SetSleepTimerIntent(),
            phrases: [
                "Set a sleep timer in \(.applicationName)",
                "Start a sleep timer in \(.applicationName)",
            ], shortTitle: "Sleep Timer", systemImageName: "moon.fill")
        AppShortcut(
            intent: CancelSleepTimerIntent(),
            phrases: [
                "Turn off the sleep timer in \(.applicationName)"
            ], shortTitle: "Turn Off Sleep Timer", systemImageName: "moon")
    }
}
