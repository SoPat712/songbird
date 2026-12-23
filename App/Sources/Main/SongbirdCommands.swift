import PlaybackEngine
import Player
import ServerKit
import SwiftUI

/// The iPad menu bar, also listed when ⌘ is held: playback and the main tabs, each with its shortcut.
/// Key presses go to a focused text field first, so Space still types a space in Search.
struct SongbirdCommands: Commands {
    let player: PlayerController?
    let accounts: AccountManager?
    let deepLinks: DeepLinks

    var body: some Commands {
        CommandMenu("Playback") {
            Button(player?.isPlaying == true ? "Pause" : "Play") { player?.togglePlayPause() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(player?.currentTrack == nil)
            Button("Next Song") { player?.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(player?.currentTrack == nil)
            Button("Previous Song") { player?.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(player?.currentTrack == nil)
            Divider()
            Toggle(
                "Shuffle",
                isOn: Binding(
                    get: { player?.queue.isShuffled ?? false },
                    set: { player?.setShuffle($0) }
                )
            )
            .disabled(player?.currentTrack == nil)
            Picker(
                "Repeat",
                selection: Binding(
                    get: { player?.queue.repeatMode ?? .off },
                    set: { player?.setRepeat($0) }
                )
            ) {
                Text("Off").tag(RepeatMode.off)
                Text("All").tag(RepeatMode.all)
                Text("One").tag(RepeatMode.one)
            }
            .disabled(player?.currentTrack == nil)
        }
        CommandMenu("Go") {
            Button("Now Playing") { deepLinks.go(to: .nowPlaying) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(player?.currentTrack == nil)
            Divider()
            Button("Home") { deepLinks.go(to: .tab(.home)) }
                .keyboardShortcut("1", modifiers: .command)
            Button("Library") { deepLinks.go(to: .tab(.library)) }
                .keyboardShortcut("2", modifiers: .command)
            // Only there where the tab is.
            if accounts?.musicFeatures.showsForYou == true {
                Button("For You") { deepLinks.go(to: .tab(.forYou)) }
                    .keyboardShortcut("3", modifiers: .command)
            }
            Button("Search") { deepLinks.go(to: .tab(.search)) }
                .keyboardShortcut("f", modifiers: .command)
        }
    }
}
