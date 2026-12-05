import AppIntents
import WatchLink

/// Play/pause from the Smart Stack card. WidgetKit runs playback intents in the app, which tells the iPhone.
struct TogglePhonePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Play or pause Songbird" }
    static var description: IntentDescription { "Play or pause the song Songbird is playing on your iPhone." }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let model = WatchModel.current else { throw WatchFailure.unavailable }
        try await model.togglePlayPauseFromIntent()
        return .result()
    }
}
