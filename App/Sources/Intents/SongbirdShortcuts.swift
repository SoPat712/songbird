import AppIntents

struct SongbirdShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayPlaylistIntent(),
            phrases: [
                "Play \(\.$playlist) in \(.applicationName)"
            ], shortTitle: "Play playlist", systemImageName: "music.note.list")
        AppShortcut(
            intent: ShuffleLibraryIntent(),
            phrases: [
                "Shuffle my library in \(.applicationName)"
            ], shortTitle: "Shuffle library", systemImageName: "shuffle")
        AppShortcut(
            intent: PauseSongbirdIntent(),
            phrases: [
                "Pause \(.applicationName)"
            ], shortTitle: "Pause", systemImageName: "pause.fill")
        AppShortcut(
            intent: NextSongIntent(),
            phrases: [
                "Next song in \(.applicationName)"
            ], shortTitle: "Next song", systemImageName: "forward.end.fill")
        AppShortcut(
            intent: WhatsPlayingIntent(),
            phrases: [
                "What's playing in \(.applicationName)"
            ], shortTitle: "What's playing", systemImageName: "waveform")
    }
}
