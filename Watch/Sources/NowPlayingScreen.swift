import SwiftUI
import WatchLink

/// The song, the line being sung and the transport; Saved, the iPhone's volume and Up next sit in the bottom bar
/// (see `WatchRootView`).
struct NowPlayingScreen: View {
    @Environment(WatchModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let now = model.nowPlaying {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    ScrollView { content(for: now) }
                } else {
                    content(for: now)
                }
            }
            .overlay(alignment: .top) { notice }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Nothing playing")
                    .font(.headline)
                Button("Library") { model.path = [.library] }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func content(for now: WatchNowPlaying) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(now.song.title)
                    .font(.footnote.weight(.semibold))
                Text(subtitle(for: now))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            SungLines(lyrics: model.currentLyrics, now: now) {
                CoverView(url: now.song.artwork, size: 64, pixels: WatchLink.largeArtworkPixels)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            TransportControls(now: now)
        }
    }

    private func subtitle(for now: WatchNowPlaying) -> String {
        guard let device = now.device else { return now.song.artist }
        return String(localized: "\(now.song.artist) · \(device)")
    }

    /// Says why taps aren't landing, in place of guessing.
    @ViewBuilder
    private var notice: some View {
        if !model.isReachable || model.failure != nil {
            Label(
                model.failure == .offline ? "Server unavailable" : "Open Songbird on your iPhone",
                systemImage: model.failure == .offline ? "wifi.slash" : "iphone.slash"
            )
            .font(.caption2)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.thinMaterial, in: .capsule)
            .transition(.opacity)
        }
    }
}

private struct TransportControls: View {
    let now: WatchNowPlaying
    @Environment(WatchModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            Button {
                model.previous()
            } label: {
                Label("Previous", systemImage: "backward.fill")
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
            }
            Spacer(minLength: 0)
            Button {
                model.togglePlayPause()
            } label: {
                Label(now.isPlaying ? "Pause" : "Play", systemImage: now.isPlaying ? "pause.fill" : "play.fill")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .font(.title2)
            .contentTransition(.symbolEffect(.replace))
            Spacer(minLength: 0)
            Button {
                model.next()
            } label: {
                Label("Next", systemImage: "forward.fill")
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(.rect)
            }
            .disabled(!now.canGoNext)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.title3)
        .frame(minHeight: 44)
        .disabled(!model.isReachable)
    }
}

/// Saved, the iPhone's volume and Up next.
struct NowPlayingToolbar: ToolbarContent {
    let now: WatchNowPlaying
    let isFocused: Bool
    let model: WatchModel

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            let saved = now.isSaved == true
            Button(saved ? "Remove from Favorites" : "Favorite", systemImage: saved ? "star.fill" : "star") { model.setSaved(!saved) }
                .foregroundStyle(.primary)
                .disabled(now.isSaved == nil || !model.isReachable)
            // The crown turns the iPhone's own volume: casting, the sound comes from the Cast device and the
            // crown changed nothing it could hear, and with the iPhone out of reach it moved nothing at all.
            if model.isReachable, now.device == nil {
                VolumeControl(isFocused: isFocused)
                    .accessibilityLabel("iPhone volume")
            }
            Button("Up Next", systemImage: "list.bullet") { model.path.append(.upNext) }
        }
    }
}
