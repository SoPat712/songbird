import AppIntents
import DesignSystem
import SongbirdModels
import SwiftUI
import WidgetKit

/// AudioPlaybackIntent dispatches to the matching intent in the app process.
/// The extension deliberately has no player engine, server session, or credentials.
struct TogglePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Play or pause Songbird" }
    static var description: IntentDescription { "Play or pause the current song in Songbird." }

    func perform() async throws -> some IntentResult {
        try PlaybackIntentError.requireApp()
        return .result()
    }
}

struct SetPlaybackIntent: AudioPlaybackIntent, SetValueIntent {
    static var title: LocalizedStringResource { "Set Songbird playback" }
    static var description: IntentDescription { "Play or pause the current song in Songbird." }

    @Parameter(title: LocalizedStringResource("Playing", comment: "Whether audio playback is active.")) var value: Bool

    init() {}
    init(value: Bool) { self.value = value }

    func perform() async throws -> some IntentResult {
        try PlaybackIntentError.requireApp()
        return .result()
    }
}

private enum PlaybackIntentError: LocalizedError {
    case requiresApp

    static func requireApp() throws { throw Self.requiresApp }

    var errorDescription: String? {
        String(
            localized: "Playback must run in Songbird. Open Songbird and start listening, then try this control again.")
    }
}

struct PlaybackControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WidgetSnapshot.controlKind, provider: PlaybackControlValueProvider()) {
            isPlaying in
            ControlWidgetToggle("Songbird", isOn: isPlaying, action: SetPlaybackIntent()) { playing in
                Label(
                    playing ? String(localized: "Playing") : String(localized: "Paused"),
                    systemImage: playing ? "pause.fill" : "play.fill")
            }
            .tint(SongbirdColor.accent)
        }
        .displayName("Play or pause")
        .description("Control playback in Songbird.")
    }
}

private struct PlaybackControlValueProvider: ControlValueProvider {
    var previewValue: Bool { true }

    func currentValue() async throws -> Bool {
        await Task.detached(priority: .utility) {
            WidgetSharedData.loadSnapshot().nowPlaying?.isPlaying ?? false
        }.value
    }
}
