import SwiftUI
import WidgetKit

#Preview("Now playing", as: .systemSmall) {
    NowPlayingWidget()
} timeline: {
    SongbirdWidgetEntry.preview
}

#Preview("Recently played", as: .systemMedium) {
    RecentlyPlayedWidget()
} timeline: {
    SongbirdWidgetEntry.preview
}

#Preview("Pinned playlists", as: .systemLarge) {
    PinnedPlaylistsWidget()
} timeline: {
    SongbirdWidgetEntry.preview
}

#Preview("Circular playback", as: .accessoryCircular) {
    NowPlayingWidget()
} timeline: {
    SongbirdWidgetEntry.preview
}

#Preview("Rectangular playback", as: .accessoryRectangular) {
    NowPlayingWidget()
} timeline: {
    SongbirdWidgetEntry.preview
}

#Preview("Recently played, accessible type", traits: .fixedLayout(width: 360, height: 170)) {
    RecentlyPlayedWidgetView(snapshot: SongbirdWidgetEntry.preview.snapshot)
        .environment(\.dynamicTypeSize, .accessibility2)
        .containerBackground(.background, for: .widget)
}

#Preview("Pinned playlists, tinted", traits: .fixedLayout(width: 360, height: 378)) {
    PinnedPlaylistsWidgetView(snapshot: SongbirdWidgetEntry.preview.snapshot)
        .environment(\.widgetRenderingMode, .accented)
        .containerBackground(.background, for: .widget)
}
