import AppIntents
import SwiftUI
import WidgetKit

@main
struct SongbirdWatchWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingCard()
        LauncherComplication()
    }
}

/// The matching declaration in the Watch app sends the command to the iPhone; WidgetKit runs playback intents in
/// the app, so this one only stands in for it here.
struct TogglePhonePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Play or Pause" }
    static var description: IntentDescription { "Play or pause the song Songbird is playing on your iPhone." }

    /// What the card's button said when it was drawn, which may no longer be what the iPhone does.
    @Parameter(title: "Play") var plays: Bool

    init() {}

    init(plays: Bool) { self.plays = plays }

    func perform() async throws -> some IntentResult {
        try WidgetIntentError.requireApp()
        return .result()
    }
}

private enum WidgetIntentError: LocalizedError {
    case requiresApp

    static func requireApp() throws { throw Self.requiresApp }

    var errorDescription: String? { String(localized: "Open Songbird on your Watch to control playback.") }
}

private struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WatchWidgetSnapshot?

    /// The Smart Stack raises the card while something plays.
    var relevance: TimelineEntryRelevance? {
        TimelineEntryRelevance(score: snapshot?.isPlaying == true ? 80 : snapshot?.title == nil ? 0 : 20)
    }
}

/// The app reloads the timelines when the song or play state changes; nothing here polls.
private struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(
            date: .now,
            snapshot: WatchWidgetSnapshot(title: "Two Moons Over Ohio", artist: "Juno Reyes", isPlaying: true))
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(
            context.isPreview
                ? placeholder(in: context) : SnapshotEntry(date: .now, snapshot: WatchWidgetSnapshot.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = WatchWidgetSnapshot.read()
        var entries = [SnapshotEntry(date: .now, snapshot: snapshot?.asOf(.now))]
        // An iPhone that is switched off mid-song sends nothing more, and the card said Playing for days.
        if let ends = snapshot?.ends, ends > .now {
            entries.append(SnapshotEntry(date: ends, snapshot: snapshot?.asOf(ends)))
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

/// The Smart Stack card: the song on the iPhone, with play/pause.
struct NowPlayingCard: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchWidgetSnapshot.nowPlayingKind, provider: SnapshotProvider()) { entry in
            NowPlayingCardView(snapshot: entry.snapshot)
                .containerBackground(Color.songbirdAccent.gradient.opacity(0.3), for: .widget)
        }
        .configurationDisplayName("Now Playing")
        .description("The song Songbird is playing on your iPhone.")
        .supportedFamilies([.accessoryRectangular])
    }
}

private struct NowPlayingCardView: View {
    let snapshot: WatchWidgetSnapshot?

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Label("Songbird", systemImage: "music.note")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.songbirdAccent)
                    .widgetAccentable()
                if let title = snapshot?.title {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(snapshot?.artist ?? "")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Nothing playing")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if snapshot?.title != nil {
                Button(intent: TogglePhonePlaybackIntent(plays: snapshot?.isPlaying != true)) {
                    Image(systemName: snapshot?.isPlaying == true ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(minWidth: 36, maxHeight: .infinity)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(snapshot?.isPlaying == true ? "Pause" : "Play")
            }
        }
    }
}

/// A watch face shortcut that opens Songbird.
struct LauncherComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchWidgetSnapshot.launcherKind, provider: LauncherProvider()) { _ in
            LauncherView()
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Songbird")
        .description("Opens Songbird.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline])
    }
}

private struct LauncherEntry: TimelineEntry {
    let date: Date
}

private struct LauncherProvider: TimelineProvider {
    func placeholder(in context: Context) -> LauncherEntry { LauncherEntry(date: .now) }

    func getSnapshot(in context: Context, completion: @escaping (LauncherEntry) -> Void) {
        completion(LauncherEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LauncherEntry>) -> Void) {
        completion(Timeline(entries: [LauncherEntry(date: .now)], policy: .never))
    }
}

private struct LauncherView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("Songbird", systemImage: "music.note")
        case .accessoryCorner:
            Image(systemName: "music.note")
                .font(.title3)
                .widgetAccentable()
                .widgetLabel("Songbird")
        default:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "music.note")
                    .font(.title3.weight(.semibold))
                    .widgetAccentable()
            }
            .accessibilityLabel("Songbird")
        }
    }
}
