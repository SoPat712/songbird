import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

extension Color {
    /// Driving Mode's near-black page, dark enough for a car at night.
    static let drivingBackground = Color(red: 11 / 255, green: 11 / 255, blue: 13 / 255)
}

/// Large playback controls and listening shortcuts for Driving Mode.
struct DrivingModeView: View {
    /// It says itself when playback stops, so the player underneath doesn't as well.
    static var isShowing = false
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var shortcut: DrivingShortcut?
    @State private var library = DrivingLibrary()
    @State private var previousIdleTimerSetting: Bool?
    @State private var playbackFailure: PlayerController.PlaybackFailure?

    var body: some View {
        // Keep the idle timer's lifecycle shared with the shortcut pages.
        ZStack {
            if let shortcut {
                DrivingShortcutView(shortcut: shortcut, library: library, back: { self.shortcut = nil })
            } else {
                DrivingModeContent(
                    track: player.currentTrack,
                    position: player.position,
                    duration: player.duration,
                    isPlaying: player.isPlaying,
                    canGoNext: player.queue.peekNext() != nil || player.queue.repeatMode == .all,
                    done: { dismiss() },
                    previous: player.previous,
                    togglePlayback: player.togglePlayPause,
                    next: player.next,
                    openShortcut: { shortcut = $0 }
                )
                // Everything here is large already; at the accessibility sizes the words pushed the play button off
                // the screen, where a driver would have to scroll for it.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }
        .preferredColorScheme(.dark)
        .task(id: libraryRequest) {
            await library.load(
                libraryRequest, connection: accounts.currentMusicConnection, service: accounts.drivingService)
        }
        .onAppear {
            Self.isShowing = true
            if previousIdleTimerSetting == nil {
                previousIdleTimerSetting = UIApplication.shared.isIdleTimerDisabled
            }
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            Self.isShowing = false
            restoreIdleTimer()
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                UIApplication.shared.isIdleTimerDisabled = true
            } else if let previousIdleTimerSetting {
                UIApplication.shared.isIdleTimerDisabled = previousIdleTimerSetting
            }
        }
        .onChange(of: accounts.currentAccountId) { shortcut = nil }
        // Only what happens while driving, and only when the music stopped: a skipped song goes by in the pill.
        .onChange(of: player.playbackFailure) {
            guard let failure = player.playbackFailure, !failure.skipped else { return }
            playbackFailure = failure
        }
        .additionNotice([], playback: player.playbackNotice)
        .alert(
            "Playback stopped",
            isPresented: Binding(
                get: { playbackFailure != nil },
                set: { if !$0 { playbackFailure = nil } }
            )
        ) {
            Button("OK", role: .cancel) { playbackFailure = nil }
        } message: {
            Text(playbackFailure?.message ?? "")
        }
    }

    private var libraryRequest: DrivingLibrary.Request {
        DrivingLibrary.Request(
            source: accounts.currentLibrarySource, isOffline: OfflinePages.isOffline(accounts: accounts),
            readsMixes: accounts.drivingService?.readsMixes == true && accounts.musicFeatures.music.mixes)
    }

    private func restoreIdleTimer() {
        if let previousIdleTimerSetting {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerSetting
            self.previousIdleTimerSetting = nil
        }
    }
}

extension AccountManager {
    /// The server's own mixes come from here, where it has any.
    var drivingService: AllstarrService? {
        guard let connection = currentConnection, connection.isAllstarr else { return nil }
        return AllstarrService(connection: connection, capabilities: currentCapabilities)
    }
}

private struct DrivingModeContent: View {
    let track: PlayableTrack?
    let position: TimeInterval
    let duration: TimeInterval?
    let isPlaying: Bool
    let canGoNext: Bool
    let done: @MainActor () -> Void
    let previous: @MainActor () -> Void
    let togglePlayback: @MainActor () -> Void
    let next: @MainActor () -> Void
    let openShortcut: @MainActor (DrivingShortcut) -> Void
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @State private var transportFeedback = false
    @ScaledMetric(relativeTo: .subheadline) private var drivingFontSize: CGFloat = 14

    var body: some View {
        GeometryReader { geometry in
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView {
                    VStack(spacing: 32) {
                        header
                        songBlock
                        transport
                        shortcuts
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.hidden)
            } else if isPhoneLandscape {
                ScrollView {
                    landscape
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                        .frame(minHeight: geometry.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else if geometry.size.width > geometry.size.height {
                landscape
                    .padding(.horizontal, 20)
            } else {
                portrait
                    .padding(.horizontal, 20)
            }
        }
        .background(Color.drivingBackground.ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(SongbirdColor.accent)
    }

    private var portrait: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: 24)
            songBlock
            Spacer(minLength: 24)
            transport
            Spacer(minLength: 24)
            shortcuts
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var landscape: some View {
        VStack(spacing: 12) {
            header
            HStack(spacing: 24) {
                songBlock
                    .frame(maxWidth: .infinity)
                VStack(spacing: 24) {
                    transport
                    shortcuts
                }
                .frame(minWidth: 320, maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var header: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 6) {
                Image(systemName: "car")
                    .font(.system(size: 16))
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                Text("Driving")
            }
            .font(.system(size: drivingFontSize, weight: .bold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(.secondarySystemBackground), in: .capsule)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Driving Mode")
            .accessibilityAddTraits(.isHeader)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button(action: done) {
                Text("Done")
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .frame(minWidth: 44, minHeight: 48)
                    .background(Color(.tertiarySystemBackground), in: .capsule)
            }
            .buttonStyle(DrivingButtonStyle())
            .accessibilityLabel("Done, exit Driving Mode")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var songBlock: some View {
        VStack(spacing: 22) {
            trackHeader
            progress
        }
    }

    private var trackHeader: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
            : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            ArtworkImage(url: track?.artworkURL, cornerRadius: SongbirdRadius.coverHero)
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.map { MediaTitleFormatting.song($0.title) } ?? String(localized: "Nothing playing"))
                    .font(.title.weight(.heavy))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .accessibilityAddTraits(.isHeader)
                if let track {
                    Text(MediaTitleFormatting.artist(track.artist))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var progress: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Color(.tertiarySystemBackground)
                    SongbirdColor.accent
                        .frame(width: geometry.size.width * fraction)
                }
                .clipShape(.rect(cornerRadius: SongbirdRadius.mark))
            }
            .frame(height: 8)
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(NowPlayingTime.string(elapsed))
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(total > 0 ? "−\(NowPlayingTime.string(total - elapsed))" : "–:––")
            }
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback progress")
        .accessibilityValue(
            total > 0
                ? String(
                    localized:
                        "\(NowPlayingTime.string(elapsed)) elapsed, \(NowPlayingTime.string(total - elapsed)) remaining"
                )
                : String(localized: "\(NowPlayingTime.string(elapsed)) elapsed, duration unavailable"))
    }

    private var transport: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 24) {
                    previousButton
                    playButton
                    nextButton
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        previousButton
                        Spacer(minLength: 0)
                        playButton
                        Spacer(minLength: 0)
                        nextButton
                        Spacer(minLength: 0)
                    }
                    VStack(spacing: 18) {
                        playButton
                        HStack(spacing: 24) {
                            previousButton
                            nextButton
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(track == nil)
        .sensoryFeedback(.impact(weight: .light), trigger: transportFeedback)
    }

    private var previousButton: some View {
        transportButton(String(localized: "Previous"), symbol: "backward.fill", action: previous)
    }

    private var nextButton: some View {
        transportButton(String(localized: "Next"), symbol: "forward.fill", action: next)
            .disabled(!canGoNext)
            .opacity(canGoNext ? 1 : 0.4)
    }

    private var playButton: some View {
        Button {
            transportFeedback.toggle()
            togglePlayback()
        } label: {
            PlayPauseGlyph(isPlaying: isPlaying, size: 52)
                .foregroundStyle(SongbirdColor.onAccent)
                .frame(width: 128, height: 128)
                .background(SongbirdColor.accent, in: .circle)
                .accessibilityHidden(true)
        }
        .buttonStyle(DrivingButtonStyle())
        .accessibilityLabel(isPlaying ? String(localized: "Pause") : String(localized: "Play"))
    }

    private func transportButton(_ title: String, symbol: String, action: @escaping @MainActor () -> Void) -> some View
    {
        Button {
            transportFeedback.toggle()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 42))
                .frame(width: 96, height: 96)
                .background(Color(.secondarySystemBackground), in: .circle)
                .accessibilityHidden(true)
        }
        .buttonStyle(DrivingButtonStyle())
        .accessibilityLabel(title)
    }

    private var shortcuts: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            shortcutButton(
                String(localized: "Favorites", comment: "Shortcut to favorite songs."), symbol: "star.fill",
                destination: .saved)
            if accounts?.musicFeatures.music.mixes != false {
                shortcutButton(String(localized: "Mixes"), symbol: "sparkle", destination: .mixes)
            }
            shortcutButton(String(localized: "Up next"), symbol: "list.bullet", destination: .queue)
        }
    }

    private func shortcutButton(_ title: String, symbol: String, destination: DrivingShortcut) -> some View {
        Button {
            openShortcut(destination)
        } label: {
            VStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 32))
                    .foregroundStyle(SongbirdColor.accent)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.body.bold())
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 12)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 108)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.cardLarge))
        }
        .buttonStyle(DrivingButtonStyle())
        .accessibilityLabel(title)
    }

    private var fraction: Double {
        total > 0 ? elapsed / total : 0
    }

    private var total: TimeInterval {
        duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
    }

    private var elapsed: TimeInterval {
        guard position.isFinite else { return 0 }
        return total > 0 ? min(max(0, position), total) : max(0, position)
    }
}

struct DrivingButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

#Preview {
    DrivingModeContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 252),
        position: 96, duration: 252, isPlaying: true, canGoNext: true,
        done: {}, previous: {}, togglePlayback: {}, next: {}, openShortcut: { _ in }
    )
    .preferredColorScheme(.dark)
}

#Preview("Large text") {
    DrivingModeContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 252),
        position: 96, duration: 252, isPlaying: false, canGoNext: false,
        done: {}, previous: {}, togglePlayback: {}, next: {}, openShortcut: { _ in }
    )
    .preferredColorScheme(.dark)
    .environment(\.dynamicTypeSize, .accessibility5)
}

#Preview("Landscape", traits: .fixedLayout(width: 844, height: 390)) {
    DrivingModeContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 252),
        position: 96, duration: 252, isPlaying: true, canGoNext: true,
        done: {}, previous: {}, togglePlayback: {}, next: {}, openShortcut: { _ in }
    )
    .preferredColorScheme(.dark)
}
