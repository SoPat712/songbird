import SongbirdModels
import SwiftUI
import WidgetKit

@main
struct SongbirdWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        RecentlyPlayedWidget()
        PinnedPlaylistsWidget()
        PlaybackControl()
        LyricsLiveActivity()
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.nowPlayingKind, provider: SongbirdTimelineProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
                .environment(\.widgetArtworkImages, entry.images)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Now playing")
        .description("Your current song, playback controls, and listening progress.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(false)
    }
}

struct RecentlyPlayedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.recentlyPlayedKind, provider: SongbirdTimelineProvider()) { entry in
            RecentlyPlayedWidgetView(snapshot: entry.snapshot)
                .environment(\.widgetArtworkImages, entry.images)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Recently played")
        .description("Return to albums and playlists you’ve listened to recently.")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}

struct PinnedPlaylistsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.playlistsKind, provider: SongbirdTimelineProvider()) { entry in
            PinnedPlaylistsWidgetView(snapshot: entry.snapshot)
                .environment(\.widgetArtworkImages, entry.images)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Made for you")
        .description("Open your pinned playlists, with a featured artwork mosaic.")
        .supportedFamilies([.systemLarge])
        .contentMarginsDisabled()
    }
}
