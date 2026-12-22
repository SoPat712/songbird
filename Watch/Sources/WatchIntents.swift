import AppIntents
import WatchLink

/// Play/pause from the Smart Stack card. WidgetKit runs playback intents in the app, which tells the iPhone.
struct TogglePhonePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Play or Pause" }
    static var description: IntentDescription { "Play or pause the song Songbird is playing on your iPhone." }

    /// What the card's button said when it was drawn, which may no longer be what the iPhone does.
    @Parameter(title: "Play") var plays: Bool

    init() {}

    init(plays: Bool) { self.plays = plays }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let model = WatchModel.current else { throw WatchFailure.unavailable }
        try await model.setPlayingFromIntent(plays)
        return .result()
    }
}
