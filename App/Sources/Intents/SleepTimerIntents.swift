import AppIntents
import Foundation
import Player

/// When a sleep timer shortcut stops the music, as the sleep timer sheet offers it.
enum SleepTimerStop: String, AppEnum {
    case afterTime, endOfSong, endOfAlbum

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Sleep timer"
    // Read inside the action's sentence: "Stop music after 30 minutes", "Stop music at the end of the song".
    static var caseDisplayRepresentations: [SleepTimerStop: DisplayRepresentation] {
        [
            .afterTime: "after",
            .endOfSong: "at the end of the song",
            .endOfAlbum: "at the end of the album",
        ]
    }
}

/// Starts the same timer as the sheet in Now Playing, replacing one that is running.
struct SetSleepTimerIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Set a sleep timer in Songbird"
    static let description = IntentDescription("Pause music after a set time, or at the end of the song or album.")

    @Parameter(title: "Stop", default: .afterTime) var stop: SleepTimerStop
    // App Intents reads the range at build time, so it must be a literal: the longest the sheet's wheel sets.
    @Parameter(title: "Minutes", default: 30, inclusiveRange: (1, 1439))
    var minutes: Int

    static var parameterSummary: some ParameterSummary {
        When(\.$stop, .equalTo, .afterTime) {
            Summary("Stop music \(\.$stop) \(\.$minutes) minutes")
        } otherwise: {
            Summary("Stop music \(\.$stop)")
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (_, player) = try await SongbirdIntentRuntime.shared.ready()
        let request: SleepTimerRequest =
            switch stop {
            case .afterTime: .length(minutes: minutes)
            case .endOfSong: .endOfSong
            case .endOfAlbum: .endOfAlbum
            }
        switch request {
        case .minutes(let length):
            player.startSleepTimer(minutes: length)
            return .result(dialog: "Music stops in \(SleepTimerLength.text(minutes: length)).")
        case .endOfSong, .endOfAlbum:
            // A launch from Shortcuts may arrive before the saved queue is back, and the song's end needs the song.
            await player.waitForQueueRestoration()
            guard player.currentTrack != nil else { throw PlaybackIntentError.nothingPlaying }
            if request == .endOfSong {
                player.startSleepTimerAtEndOfTrack()
            } else {
                player.startSleepTimerAtEndOfAlbum()
            }
            guard player.sleepTimer != nil else { throw PlaybackIntentError.nothingPlaying }
            if request == .endOfSong { return .result(dialog: "Music stops at the end of the song.") }
            return .result(dialog: "Music stops at the end of the album.")
        }
    }
}

struct CancelSleepTimerIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Turn off the sleep timer in Songbird"
    static let description = IntentDescription("Turn off Songbird's sleep timer and keep the music playing.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (_, player) = try await SongbirdIntentRuntime.shared.ready()
        guard player.sleepTimer != nil else { return .result(dialog: "There's no sleep timer on.") }
        player.cancelSleepTimer()
        return .result(dialog: "The sleep timer is off.")
    }
}
