import ActivityKit
import DesignSystem
import SongbirdModels
import SwiftUI
import UIKit
import WidgetKit

/// The playing song's lyric on the Lock Screen, in the Dynamic Island, on the car's Dashboard and in the Apple Watch's
/// Smart Stack. The app sends a new
/// state as each line starts (`LyricsActivityBridge`); this only draws it, with the views the app's test screen uses
/// (`LyricsActivityViews`).
struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            LyricsActivityContent(display: context.display, cover: LyricsActivityArtwork.image(context.state.coverFile))
                .activityBackgroundTint(Color.black.opacity(0.45))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(WidgetSharedData.nowPlayingURL)
        } dynamicIsland: { context in
            let display = context.display
            // Read once for every part of the island.
            let cover = LyricsActivityArtwork.image(context.state.coverFile)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LyricsActivityCoverView(image: cover, side: 52)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    LyricsActivityIslandTop(display: display)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    LyricsActivityIslandMark(display: display)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    LyricsActivityLinesView(display: display, isLarge: true)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 4)
                }
            } compactLeading: {
                LyricsActivityCoverView(image: cover, side: 24)
            } compactTrailing: {
                LyricsActivityIslandMark(display: display)
            } minimal: {
                LyricsActivityCoverView(image: cover, side: 24)
            }
            .widgetURL(WidgetSharedData.nowPlayingURL)
            .keylineTint(.white.opacity(0.5))
        }
        // Without a size of its own the car shows the closed island's two parts: a cover and a symbol, no words.
        .supplementalActivityFamilies([.small])
    }
}

private struct LyricsActivityContent: View {
    let display: LyricsActivityDisplay
    let cover: CGImage?
    @Environment(\.activityFamily) private var family

    var body: some View {
        switch family {
        case .small: LyricsActivitySmallView(display: display, cover: cover)
        default: LyricsActivityLockScreenView(display: display, cover: cover)
        }
    }
}

extension ActivityViewContext<LyricsActivityAttributes> {
    fileprivate var display: LyricsActivityDisplay {
        LyricsActivityDisplay(
            title: state.title, artist: state.artist, line: state.line, next: state.next,
            translation: state.translation,
            isBreak: state.isBreak, isPlaying: state.isPlaying, isStale: isStale
        )
    }
}

/// The cover the app wrote for the lyric: a 144-pixel JPEG of a few kilobytes in the shared container's caches, sized
/// for the Lock Screen (iOS drops a Live Activity whose images are larger than it shows them). The home-screen
/// widget's cover, read through its snapshot, never showed in the island.
enum LyricsActivityArtwork {
    nonisolated(unsafe) private static var reported: Set<String> = []

    static func image(_ name: String?) -> CGImage? {
        guard let name else { return nil }
        guard let url = LyricsActivityFiles.cover(named: name),
            let image = UIImage(contentsOfFile: url.path(percentEncoded: false))?.cgImage
        else {
            if reported.insert(name).inserted {
                let exists = LyricsActivityFiles.cover(named: name).map {
                    FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
                }
                LyricsActivityFiles.log(
                    "event=cover-unreadable name=\(name) exists=\(exists.map(String.init) ?? "no folder")",
                    from: "widget")
            }
            return nil
        }
        return image
    }
}
