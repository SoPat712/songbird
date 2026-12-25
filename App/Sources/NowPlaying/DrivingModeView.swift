import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// Large playback controls and listening shortcuts for Driving Mode.
struct DrivingModeView: View {
    /// It says itself when playback stops, so the player underneath doesn't as well.
    static var isShowing = false
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shortcut: DrivingShortcut?
    @State private var library = DrivingLibrary()
    @State private var colors = DrivingColors.plain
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
                    time: {
                        DrivingTime(
                            position: player.position, duration: player.duration,
                            isMoving: player.timingAnchor.rate > 0)
                    },
                    isPlaying: player.isPlaying,
                    canGoNext: player.queue.peekNext() != nil || player.queue.repeatMode == .all,
                    done: { dismiss() },
                    previous: player.previous,
                    togglePlayback: player.togglePlayPause,
                    next: player.next,
                    openShortcut: { shortcut = $0 }
                )
            }
        }
        .environment(\.drivingColors, colors)
        .preferredColorScheme(.dark)
        .onChange(of: cover, initial: true) {
            // The player underneath has read them already, so the page opens in them.
            if let known = ArtworkPalette.cached(for: cover) { show(DrivingColors(known)) }
        }
        .onChange(of: player.queue.peekNext()?.artworkURL, initial: true) { _, next in
            // A skip shows the next cover at once.
            if let next { ArtworkPipeline.shared.warm(next, pixelSize: 1_200) }
        }
        .task(id: cover) {
            let palette = await ArtworkPalette.load(from: cover)
            if !Task.isCancelled { show(palette.map(DrivingColors.init) ?? .plain) }
        }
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

    private var cover: URL? { player.currentTrack?.artworkURL }

    private func show(_ new: DrivingColors) {
        guard new != colors else { return }
        withAnimation(reduceMotion || colors == .plain ? nil : .easeInOut(duration: 0.8)) { colors = new }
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

struct DrivingTime {
    var position: TimeInterval
    var duration: TimeInterval?
    var isMoving = false
}

private struct DrivingModeContent: View {
    let track: PlayableTrack?
    /// Read only by the progress, so the page isn't drawn anew each time the song moves on.
    let time: @MainActor () -> DrivingTime
    let isPlaying: Bool
    let canGoNext: Bool
    let done: @MainActor () -> Void
    let previous: @MainActor () -> Void
    let togglePlayback: @MainActor () -> Void
    let next: @MainActor () -> Void
    let openShortcut: @MainActor (DrivingShortcut) -> Void
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.drivingColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var transportFeedback = false

    var body: some View {
        GeometryReader { geometry in
            let isSideways = geometry.size.width > geometry.size.height
            Group {
                if isSideways {
                    sideways(height: geometry.size.height)
                } else {
                    upright(height: geometry.size.height)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { DrivingBackdrop() }
        .foregroundStyle(.white)
        .tint(colors.bright)
        // Everything here is large already; at the accessibility sizes the words pushed the play button off the
        // screen, where a driver would have to scroll for it.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// The widest the name, the progress and the buttons get when the device is upright.
    private static let columnWidth: CGFloat = 640
    /// From this height on, a page on its side has room to spare.
    private static let tallPage: CGFloat = 560

    /// The cover takes what the buttons leave.
    private func upright(height: CGFloat) -> some View {
        let play = min(140, max(116, height * 0.18))
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                doneButton(isOnCover: track?.artworkURL != nil)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Spacer(minLength: 16)
                // In the buttons' column, which an iPad's width leaves room around.
                songName(isLarge: true)
                    .frame(maxWidth: Self.columnWidth)
            }
            .padding(.horizontal, 20)
            .frame(maxHeight: .infinity)
            .background { cover(isSideways: false) }
            VStack(spacing: 0) {
                DrivingProgress(time: time)
                    .padding(.top, 14)
                transport(play: play)
                    .padding(.vertical, 14)
                VStack(spacing: 8) {
                    shortcuts(rowHeight: min(74, max(56, height * 0.095)))
                }
            }
            .frame(maxWidth: Self.columnWidth)
            .padding(.horizontal, 20)
            .padding(.bottom, 6)
        }
    }

    private func sideways(height: CGFloat) -> some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 14) {
                Spacer(minLength: 0)
                songName(isLarge: false)
                DrivingProgress(time: time)
            }
            .padding(.leading, 20)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { cover(isSideways: true).padding(.trailing, -24) }
            VStack(spacing: 12) {
                doneButton(isOnCover: false)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                // An iPad is taller than the buttons need: "Done" stays in its corner, and they stand in the middle.
                if height > Self.tallPage { Spacer(minLength: 0) }
                transport(play: min(140, max(96, height * 0.34)))
                HStack(spacing: 12) { shortcuts(rowHeight: nil) }
                    .frame(maxHeight: 170)
                if height > Self.tallPage { Spacer(minLength: 0) }
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 12)
            .padding(.trailing, 20)
        }
    }

    private func cover(isSideways: Bool) -> some View {
        ZStack {
            if let url = track?.artworkURL {
                DrivingCover(url: url, isSideways: isSideways)
                    // The last song's cover stays under the new one until that has loaded.
                    .id(url)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: track?.artworkURL)
    }

    private func doneButton(isOnCover: Bool) -> some View {
        Button(action: done) { DrivingPillLabel(title: "Done", isOnCover: isOnCover) }
            .buttonStyle(DrivingButtonStyle())
            .accessibilityLabel("Done, exit Driving Mode")
    }

    private func songName(isLarge: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.map { MediaTitleFormatting.song($0.title) } ?? String(localized: "Nothing playing"))
                .font((isLarge ? Font.largeTitle : .title).weight(.heavy))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            if let track {
                Text(MediaTitleFormatting.artist(track.artist))
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func transport(play: CGFloat) -> some View {
        let skip = play * 0.73
        return HStack(spacing: 0) {
            transportButton(String(localized: "Previous"), symbol: "backward.fill", size: skip, action: previous)
            Spacer(minLength: 6)
            Button {
                transportFeedback.toggle()
                togglePlayback()
            } label: {
                PlayPauseGlyph(isPlaying: isPlaying, size: play * 0.42)
                    .foregroundStyle(colors.onBright)
                    .frame(width: play, height: play)
                    .background(colors.bright, in: .circle)
                    .accessibilityHidden(true)
            }
            .buttonStyle(DrivingButtonStyle())
            .accessibilityLabel(isPlaying ? String(localized: "Pause") : String(localized: "Play"))
            Spacer(minLength: 6)
            transportButton(String(localized: "Next"), symbol: "forward.fill", size: skip, action: next)
                .disabled(!canGoNext)
                .opacity(canGoNext ? 1 : 0.4)
        }
        .frame(maxWidth: 420)
        .disabled(track == nil)
        .sensoryFeedback(.impact(weight: .light), trigger: transportFeedback)
    }

    private func transportButton(
        _ title: String, symbol: String, size: CGFloat, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button {
            transportFeedback.toggle()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42))
                .frame(width: size, height: size)
                .background(.white.opacity(0.13), in: .circle)
                .accessibilityHidden(true)
        }
        .buttonStyle(DrivingButtonStyle())
        .accessibilityLabel(title)
    }

    /// Wide rows of this height, or without one tiles that share what is left.
    @ViewBuilder
    private func shortcuts(rowHeight: CGFloat?) -> some View {
        shortcutButton(
            String(localized: "Favorites", comment: "Shortcut to favorite songs."), symbol: "star.fill",
            destination: .saved, rowHeight: rowHeight)
        if accounts?.musicFeatures.music.mixes != false {
            shortcutButton(String(localized: "Mixes"), symbol: "sparkle", destination: .mixes, rowHeight: rowHeight)
        }
        shortcutButton(String(localized: "Up Next"), symbol: "list.bullet", destination: .queue, rowHeight: rowHeight)
    }

    private func shortcutButton(
        _ title: String, symbol: String, destination: DrivingShortcut, rowHeight: CGFloat?
    ) -> some View {
        Button {
            openShortcut(destination)
        } label: {
            let layout =
                rowHeight == nil
                ? AnyLayout(VStackLayout(spacing: 9)) : AnyLayout(HStackLayout(spacing: 20))
            layout {
                Image(systemName: symbol)
                    .font(.system(size: 28, weight: .semibold))
                    // The symbols' own sizes differ; the words beside or below them line up.
                    .frame(width: 36, height: 34)
                    .foregroundStyle(colors.bright)
                    .accessibilityHidden(true)
                Text(title)
                    .font(rowHeight == nil ? .body.bold() : .title2.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, rowHeight == nil ? 6 : 24)
            .frame(
                maxWidth: .infinity, maxHeight: rowHeight == nil ? .infinity : nil,
                alignment: rowHeight == nil ? .center : .leading
            )
            .frame(height: rowHeight)
            .background(.white.opacity(0.11), in: .rect(cornerRadius: SongbirdRadius.cardLarge))
        }
        .buttonStyle(DrivingButtonStyle())
        .accessibilityLabel(title)
    }
}

private struct DrivingProgress: View {
    let time: @MainActor () -> DrivingTime
    @Environment(\.drivingColors) private var colors

    var body: some View {
        let time = time()
        let total = time.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        let position = time.position.isFinite ? max(0, time.position) : 0
        let elapsed = total > 0 ? min(position, total) : position

        VStack(spacing: 6) {
            NowPlayingScrubberBarLayers(
                fraction: total > 0 ? elapsed / total : 0, color: colors.bright,
                runs: time.isMoving && total > 0 ? total : nil, trackColor: .white.opacity(0.17)
            )
            .frame(height: 10)
            HStack(spacing: 8) {
                Text(NowPlayingTime.string(elapsed))
                Spacer(minLength: 0)
                Text(total > 0 ? "−\(NowPlayingTime.string(total - elapsed))" : "–:––")
            }
            .font(.body.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.75))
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
}

#if DEBUG
/// Driving Mode without a server: `fixture-driving:<options>`, joined by dashes. `pale` has a light cover, `none` no
/// cover, `long` a title of two lines, `list` shows a list's page.
struct DebugDrivingScreen: View {
    let options: Set<String>
    @State private var cover: URL?
    @State private var colors = DrivingColors.plain
    @State private var isPlaying = true

    init(query: String) { options = Set(query.split(separator: "-").map(String.init)) }

    var body: some View {
        Group {
            if options.contains("list") {
                DebugDrivingListScreen(cover: cover)
            } else {
                DrivingModeContent(
                    track: PlayableTrack(
                        id: "sample",
                        title: options.contains("long")
                            ? "Two Moons Over Ohio and Every Road Between Them" : "Two Moons Over Ohio",
                        artist: "Juno Reyes & Ada Mirren", duration: 252, artworkURL: cover),
                    time: { DrivingTime(position: 96, duration: 252) }, isPlaying: isPlaying, canGoNext: true,
                    done: {}, previous: {}, togglePlayback: { isPlaying.toggle() }, next: {}, openShortcut: { _ in })
            }
        }
        .environment(\.drivingColors, colors)
        .preferredColorScheme(.dark)
        .task {
            guard !options.contains("none"),
                let url = DebugArtworkFile.landscape(pale: options.contains("pale"))
            else { return }
            cover = url
            if let palette = await ArtworkPalette.load(from: url) { colors = DrivingColors(palette) }
        }
    }
}
#endif

#Preview {
    DrivingModeContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 252),
        time: { DrivingTime(position: 96, duration: 252) }, isPlaying: true, canGoNext: true,
        done: {}, previous: {}, togglePlayback: {}, next: {}, openShortcut: { _ in }
    )
    .preferredColorScheme(.dark)
}

#Preview("Landscape", traits: .fixedLayout(width: 844, height: 390)) {
    DrivingModeContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 252),
        time: { DrivingTime(position: 96, duration: 252) }, isPlaying: true, canGoNext: true,
        done: {}, previous: {}, togglePlayback: {}, next: {}, openShortcut: { _ in }
    )
    .preferredColorScheme(.dark)
}
