import SongbirdModels
import SwiftUI
import WidgetKit

struct NowPlayingWidgetView: View {
    let entry: SongbirdWidgetEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                CircularPlaybackView(entry: entry)
            case .accessoryRectangular:
                RectangularPlaybackView(entry: entry)
            default:
                SmallNowPlayingView(playing: entry.snapshot.nowPlaying)
            }
        }
        .widgetURL(WidgetSharedData.nowPlayingURL)
    }
}

private struct SmallNowPlayingView: View {
    let playing: WidgetSnapshot.NowPlaying?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .caption) private var controlSize = 12.0

    private var foreground: Color { renderingMode == .fullColor ? .white : .primary }

    var body: some View {
        ZStack(alignment: .bottom) {
            WidgetArtwork(file: playing?.artworkFile, itemID: playing?.id ?? "")
                .mask {
                    if renderingMode == .fullColor {
                        Rectangle()
                    } else {
                        // Tinted and clear widgets draw every color as one, so a band behind the title would hide
                        // it. The cover fades out above the title instead.
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0.5), .init(color: .clear, location: 0.72),
                            ], startPoint: .top, endPoint: .bottom)
                    }
                }
            HStack(alignment: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(playing.map { MediaTitleFormatting.song($0.title) } ?? String(localized: "Nothing playing"))
                        .font(.footnote.bold())
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    Text(
                        playing.map { MediaTitleFormatting.artist($0.artist) }
                            ?? String(localized: "Open Songbird to start listening")
                    )
                    .font(.caption2)
                    .foregroundStyle(foreground.opacity(0.8))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 7)
                .accessibilityElement(children: .combine)

                if let playing {
                    // Asks for what it says: a toggle started the song out loud after the app was closed mid-song.
                    Button(intent: SetPlaybackIntent(value: !playing.isPlaying)) {
                        Image(systemName: playing.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: controlSize, weight: .semibold))
                            .frame(width: 30, height: 30)
                            .glassEffect(.regular.interactive(), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(playing.isPlaying ? String(localized: "Pause") : String(localized: "Play"))
                    .accessibilityHint("Controls playback in Songbird")
                }
            }
            .foregroundStyle(foreground)
            .padding(.leading, 12)
            .padding(.trailing, playing == nil ? 12 : 5)
            .padding(.bottom, 5)
            .background {
                if renderingMode == .fullColor {
                    Color.black.opacity(contrast == .increased ? 1 : 0.78)
                }
            }
        }
    }
}

private struct CircularPlaybackView: View {
    let entry: SongbirdWidgetEntry

    private var playing: WidgetSnapshot.NowPlaying? { entry.snapshot.nowPlaying }

    var body: some View {
        Button(intent: SetPlaybackIntent(value: playing?.isPlaying != true)) {
            ZStack {
                AccessoryWidgetBackground()
                Circle().stroke(.primary.opacity(0.25), lineWidth: 4)
                Circle()
                    .trim(from: 0, to: playing?.fraction(at: entry.date) ?? 0)
                    .stroke(.primary, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: playing?.isPlaying == true ? "pause.fill" : "play.fill")
                    .font(.title3.weight(.semibold))
            }
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(playing == nil)
        .accessibilityLabel(
            playing.map {
                $0.isPlaying
                    ? String(localized: "Pause \(MediaTitleFormatting.song($0.title))")
                    : String(localized: "Play \(MediaTitleFormatting.song($0.title))")
            } ?? String(localized: "Nothing playing in Songbird")
        )
        .accessibilityValue(
            playing.map {
                String(
                    localized:
                        "\(Int($0.fraction(at: entry.date) * 100).formatted(.number.grouping(.never))) percent played")
            } ?? "")
    }
}

private struct RectangularPlaybackView: View {
    let entry: SongbirdWidgetEntry

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var playing: WidgetSnapshot.NowPlaying? { entry.snapshot.nowPlaying }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(playing.map { MediaTitleFormatting.song($0.title) } ?? String(localized: "Nothing playing"))
                .font(.footnote.bold())
                .lineLimit(1)
            if !dynamicTypeSize.isAccessibilitySize {
                Text(
                    playing.map { MediaTitleFormatting.artist($0.artist) }
                        ?? String(localized: "Open Songbird to start listening")
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            PlaybackProgressView(playing: playing, date: entry.date)
                .frame(height: 4)
                .padding(.top, 3)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            playing.map { "\(MediaTitleFormatting.song($0.title)), \(MediaTitleFormatting.artist($0.artist))" }
                ?? String(localized: "Nothing playing in Songbird")
        )
        .accessibilityValue(
            playing.map {
                String(
                    localized:
                        "\($0.isPlaying ? String(localized: "Playing") : String(localized: "Paused")), \(Int($0.fraction(at: entry.date) * 100).formatted(.number.grouping(.never))) percent played"
                )
            } ?? ""
        )
        .accessibilityHint("Opens Now Playing in Songbird")
    }
}

private struct PlaybackProgressView: View {
    let playing: WidgetSnapshot.NowPlaying?
    let date: Date

    var body: some View {
        Group {
            if let playing, playing.isPlaying, let duration = playing.duration,
                playing.elapsed(at: date) < duration
            {
                let start = playing.timestamp.addingTimeInterval(-playing.progress)
                ProgressView(timerInterval: start...start.addingTimeInterval(duration), countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
            } else {
                ProgressView(value: playing?.fraction(at: date) ?? 0)
            }
        }
        .progressViewStyle(.linear)
        .tint(.primary)
    }
}
