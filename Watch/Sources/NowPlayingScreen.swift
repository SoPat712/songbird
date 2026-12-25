import SwiftUI
import WatchLink

/// The song, the line being sung and the transport; Saved, the iPhone's volume and Up next sit in the bottom bar
/// (see `WatchRootView`).
struct NowPlayingScreen: View {
    @Environment(WatchModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if model.isStarting {
            // Also over a song that plays on until the new music comes: its buttons would act on what was just picked.
            VStack(spacing: 8) {
                // At its own size: given the whole page, it stood far from its label.
                ProgressView()
                    .fixedSize()
                Text("Starting")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        } else if let now = model.nowPlaying {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    ScrollView { content(for: now) }
                } else {
                    content(for: now)
                }
            }
            .scenePadding(.horizontal)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Nothing playing")
                    .font(.headline)
                // A play from the library that failed returns here, where it used to say nothing.
                notice
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Library") { model.path = [.library] }
            }
            .multilineTextAlignment(.center)
            .scenePadding(.horizontal)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func content(for now: WatchNowPlaying) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(now.song.title)
                    .font(.footnote.weight(.semibold))
                Group {
                    // In the artist's place, not over the title.
                    if hasNotice { notice } else { Text(subtitle(for: now)) }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            SungLines(lyrics: model.currentLyrics, now: now) {
                CoverView(url: now.song.artwork, size: 64, pixels: WatchLink.largeArtworkPixels, canShrink: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            TransportControls(now: now)
        }
    }

    private func subtitle(for now: WatchNowPlaying) -> String {
        switch now.trouble {
        case .waitingForConnection?: return String(localized: "Waiting for connection")
        case .waitingForServer?: return String(localized: "Waiting for the server")
        case .failed?: return String(localized: "Couldn't play")
        case nil: break
        }
        guard let device = now.device else { return now.song.artist }
        return String(localized: "\(now.song.artist) · \(device)")
    }

    private var hasNotice: Bool { model.isOutOfReach || model.failure != nil }

    /// Says why taps aren't landing, in place of guessing.
    @ViewBuilder
    private var notice: some View {
        if hasNotice {
            let failure = model.isOutOfReach ? .unavailable : model.failure ?? .unavailable
            // The iPhone answers with its app closed, so out of reach means the iPhone itself: too far away, off,
            // or not unlocked since it restarted.
            Label(model.isOutOfReach ? "iPhone not connected" : failure.notice, systemImage: failure.symbol)
                .labelIconToTitleSpacing(4)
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
            Button(saved ? "Unfavorite" : "Favorite", systemImage: saved ? "star.fill" : "star") {
                model.setSaved(!saved)
            }
            .tint(nil)
            .foregroundStyle(WatchCoverColors.symbols)
            .disabled(now.isSaved == nil || !model.isReachable)
            // The crown turns the iPhone's own volume: casting, the sound comes from the Cast device and the
            // crown changed nothing it could hear, and with the iPhone out of reach it moved nothing at all.
            if model.isReachable, now.device == nil {
                VolumeControl(isFocused: isFocused)
                    .accessibilityLabel("iPhone volume")
            }
            Button("Up Next", systemImage: "list.bullet") { model.path.append(.upNext) }
                .tint(nil)
                .foregroundStyle(WatchCoverColors.symbols)
        }
    }
}

extension WatchFailure {
    /// A short line for why a tap didn't land. Each reason has its own: a play that failed because the server
    /// didn't answer and one refused because the iPhone has no account read differently.
    var notice: LocalizedStringKey {
        switch self {
        case .signedOut: "Sign in on your iPhone"
        case .offline: "Server unavailable"
        case .signInExpired: "Server signed you out"
        case .serverTooOld: "Server needs an update"
        case .unavailable: "iPhone didn't respond"
        case .notFound: "No longer available"
        case .invalid: "Can't do that from Apple Watch"
        }
    }

    /// The same for a list that couldn't load, as a sentence.
    var listMessage: LocalizedStringKey {
        switch self {
        case .signedOut: "Sign in to Songbird on your iPhone."
        case .offline: "Your music server is unavailable."
        case .signInExpired: "Your server signed you out. Sign in again on your iPhone."
        case .serverTooOld: "Your music server is too old for Songbird. Update it and try again."
        case .unavailable: "Your iPhone didn't respond. Keep it nearby and try again."
        case .notFound: "This is no longer available."
        case .invalid: "This can't be opened on Apple Watch."
        }
    }

    var symbol: String {
        switch self {
        case .signedOut, .signInExpired: "person.crop.circle.badge.xmark"
        case .offline: "wifi.slash"
        case .unavailable: "iphone.slash"
        case .notFound, .invalid, .serverTooOld: "exclamationmark.circle"
        }
    }
}
