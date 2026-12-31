import Ambience
import DesignSystem
import LyricsKit
import PlaybackEngine
import Player
import SongbirdModels
import SwiftUI

#if DEBUG
import CryptoKit
import ImageIO
#endif

private enum NowPlayingPreviewData {
    static let song = LibraryTrack(
        track: PlayableTrack(
            id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren",
            album: "Paper Moons", albumId: "paper-moons", trackNumber: 2, duration: 252, container: "flac"
        ),
        playCount: 22,
        isFavorite: true,
        isExplicit: true
    )
    static let detail = SongDetail(
        song: song, albumTitle: "Paper Moons", year: 2026,
        quality: AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000),
        lastPlayed: Date(timeIntervalSince1970: 1_772_928_000),
        credits: [
            Credit(role: "Written by", names: ["Juno Reyes", "Ada Mirren"]),
            Credit(role: "Produced by", names: ["T. Okafor"]),
        ],
        genres: ["indie folk"], tags: ["duet", "late night"]
    )
    static let palette = ArtworkPalette(
        background: Color(red: 0.35, green: 0.09, blue: 0.19),
        primaryText: .white, secondaryText: .white.opacity(0.7), isDark: true
    )
    #if DEBUG
    /// Replaces the preview lyrics for a fixture route (see DebugFixtureScreen).
    @MainActor static var fixtureLyrics: Lyrics?
    @MainActor static var lyrics: Lyrics { fixtureLyrics ?? standardLyrics }
    #else
    static var lyrics: Lyrics { standardLyrics }
    #endif

    /// A duet whose second singer sits on the right, with a long line and a background vocal.
    #if DEBUG
    /// fixture-lyrics-long: forty short made-up lines, a new one every 2.2 s from 4 s, so line changes, the
    /// wave and lines entering from below can be recorded on the simulator.
    static let longLyrics: Lyrics = {
        let phrases = [
            "Streetlights hum a minor key", "Paper boats along the curb", "Every window holds a moon",
            "We were louder than the rain", "Count the bridges back to you", "Static on the midnight radio",
            "Carry me past the county line", "All the stars forgot our names",
        ]
        return Lyrics(
            timing: .line,
            lines: (0..<40).map { index in
                let start = 4 + Double(index) * 2.2
                return LyricLine(id: index, start: start, end: start + 2, text: phrases[index % phrases.count])
            })
    }()

    /// The same lines without their times.
    static let plainLyrics = Lyrics(
        timing: .plain, lines: longLyrics.lines.map { LyricLine(id: $0.id, start: nil, end: nil, text: $0.text) })

    /// A three-second held word on each aligned edge, followed by ordinary short words.
    static let heldLyrics = Lyrics(
        timing: .word,
        lines: [
            timedLine(0, 0, 3, "The lanterns settle down", singer: "Juno"),
            timedLine(1, 4, 7, "Ohhhhh", singer: "Juno"),
            timedLine(2, 7.4, 10.4, "Ohhhhh", singer: "Ada"),
            timedLine(3, 11, 13, "We carry home the dawn", singer: "Juno"),
        ], sourceName: "your server")

    static let translationLyrics = Lyrics(
        timing: .word,
        lines: [
            timedLine(0, 80, 90, "We left our shadows by the river", singer: "Juno"),
            timedLine(1, 90, 106, "평온한 Afternoon", singer: "Juno"),
            timedLine(2, 91, 104, "(별빛이 우리를 기다려)", part: .background),
            timedLine(3, 106, 120, "작은 창문 너머로 내일을 불러", singer: "Ada"),
            timedLine(4, 120, 130, "We'll meet where the lanterns end", singer: "Ada"),
        ], sourceName: "your server")
    #endif

    static let duetLyrics = Lyrics(
        timing: .word,
        lines: [
            timedLine(0, 80, 90, "We drove all night with the windows down", singer: "Juno"),
            timedLine(1, 90, 100, "Don't be scared to hold on, we can ride until the morning light", singer: "Ada"),
            timedLine(2, 90, 100, "(Don't be scared to hold on to the morning)", part: .background),
            timedLine(3, 100, 110, "Every streetlight knows your name", singer: "Juno"),
            timedLine(4, 110, 120, "I know you never were afraid of the dark", singer: "Ada"),
        ], sourceName: "your server")

    /// A word-timed line with its words spread evenly across the line.
    private static func timedLine(
        _ id: Int, _ start: TimeInterval, _ end: TimeInterval, _ text: String,
        part: LyricLine.Part = .lead, singer: String? = nil
    ) -> LyricLine {
        let tokens = text.split(separator: " ", omittingEmptySubsequences: false)
        let step = (end - start) / Double(max(1, tokens.count))
        let words = tokens.enumerated().map { index, token in
            LyricWord(
                start: start + Double(index) * step, end: start + Double(index + 1) * step,
                text: index == tokens.count - 1 ? String(token) : String(token) + " "
            )
        }
        return LyricLine(id: id, start: start, end: end, text: text, part: part, singer: singer, words: words)
    }

    static let standardLyrics = Lyrics(
        timing: .word,
        lines: [
            LyricLine(id: 0, start: 70, end: 90, text: "Drove all night with the windows down"),
            LyricLine(
                id: 1, start: 90, end: 106, text: "Two moons over Ohio", singer: "Juno",
                words: [
                    LyricWord(start: 90, end: 92.4, text: "Two "),
                    LyricWord(start: 93, end: 96, text: "moons "),
                    LyricWord(start: 96, end: 99, text: "over "),
                    LyricWord(start: 99, end: 106, text: "Ohio"),
                ]),
            LyricLine(id: 2, start: 90, end: 106, text: "(one for you, one for me)", part: .background),
            LyricLine(id: 3, start: 106, end: 120, text: "I never learned the names of stars", singer: "Ada"),
            LyricLine(id: 4, start: 120, end: 130, text: "but I learned yours", singer: "Ada"),
        ], sourceName: "your server")

    static var queue: PlayQueue {
        var queue = PlayQueue()
        let history = (1...14).map {
            PlayableTrack(id: "earlier-\($0)", title: "Earlier song \($0)", artist: "Juno Reyes")
        }
        let context = [
            song.track,
            PlayableTrack(
                id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes", album: "Paper Moons",
                albumId: "paper-moons"),
            PlayableTrack(
                id: "cartographer", title: "Cartographer", artist: "Juno Reyes", album: "Paper Moons",
                albumId: "paper-moons"),
        ]
        queue.start(history + context, at: 0, context: QueueContext(kind: .album, title: "Paper Moons"))
        for _ in history { queue.advance(userInitiated: true) }
        queue.playNext([
            PlayableTrack(id: "northern-lights", title: "Northern Lights", artist: "Ada Mirren"),
            PlayableTrack(id: "ember-season", title: "Ember Season", artist: "The Lantern Choir"),
        ])
        queue.appendAutoplay([PlayableTrack(id: "afterglow", title: "Afterglow", artist: "Ada Mirren")])
        return queue
    }
}

private enum NowPlayingPreviewMode: Equatable {
    case lyrics, artwork, queue
}

private struct NowPlayingPreview: View {
    @State private var mode: NowPlayingPreviewMode
    @State private var showsNotes: Bool
    @State private var queue = NowPlayingPreviewData.queue
    @State private var position: TimeInterval = 96
    @State private var scrubPreview = NowPlayingScrubPreview()
    @State private var isPlaying = true
    @State private var isFavorite = true
    @State private var showsTimer = false
    @State private var timer: SleepTimer?
    @State private var controlsAreHidden: Bool
    @State private var landscapeCoverIsHidden: Bool
    @State private var controlsHeight: CGFloat = 160
    @State private var lyricsAreLoading = false
    @State private var lyricsAreMounted: Bool
    @State private var lyricsReveal: LyricsReveal
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private let palette = NowPlayingPreviewData.palette
    private let song = NowPlayingPreviewData.song
    private var overlaysLyricsControls: Bool {
        mode == .lyrics && !isPadDevice && !usesTabletLayout
            && !dynamicTypeSize.isAccessibilitySize && verticalSizeClass != .compact
    }

    /// `loadsLyricsFor` shows the lyrics loading for that many seconds before they arrive.
    private let lyricsLoadingTime: TimeInterval
    private let revealsLyricsAfterOpening: Bool

    init(
        mode: NowPlayingPreviewMode, showsNotes: Bool = false, hidesControls: Bool = false, position: TimeInterval = 96,
        loadsLyricsFor lyricsLoadingTime: TimeInterval = 0, revealsLyricsAfterOpening: Bool = false
    ) {
        self.lyricsLoadingTime = lyricsLoadingTime
        self.revealsLyricsAfterOpening = revealsLyricsAfterOpening
        _lyricsAreLoading = State(initialValue: lyricsLoadingTime > 0)
        _lyricsAreMounted = State(initialValue: !revealsLyricsAfterOpening)
        _lyricsReveal = State(initialValue: revealsLyricsAfterOpening ? .hidden : .shown)
        _mode = State(initialValue: mode)
        _position = State(initialValue: position)
        _showsNotes = State(initialValue: showsNotes)
        _controlsAreHidden = State(initialValue: hidesControls)
        _landscapeCoverIsHidden = State(initialValue: hidesControls)
    }

    /// `-SongbirdDebugTimingBar` opens the lyrics timing bar above the controls, starting at
    /// `-SongbirdDebugTimingOffset` seconds (0 when absent), as Now Playing places it.
    @ViewBuilder private var debugTimingBar: some View {
        #if DEBUG
        if mode == .lyrics, ProcessInfo.processInfo.arguments.contains("-SongbirdDebugTimingBar") {
            LyricsTimingBar(
                offset: UserDefaults.standard.double(forKey: "SongbirdDebugTimingOffset"), color: palette.primaryText,
                onChange: { _ in }, onCommit: { _ in }, onDone: {}
            )
            .padding(.horizontal, 24)
            .padding(.bottom, controlsHeight + 6)
        }
        #endif
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                NowPlayingBackground(palette: palette)
                if verticalSizeClass == .compact, !isPadDevice {
                    landscapeStage(size: geometry.size)
                } else if dynamicTypeSize.isAccessibilitySize {
                    NowPlayingLargeTextPage(controlsStay: true) {
                        NowPlayingGrabber(color: palette.primaryText, dismiss: { dismiss() })
                        stage(side: min(320, geometry.size.width - 56))
                    } controls: {
                        controls.padding(.horizontal, 16).padding(.top, 12)
                    }
                } else {
                    VStack(spacing: 0) {
                        NowPlayingGrabber(color: palette.primaryText, dismiss: { dismiss() })
                            .padding(.top, -5)
                            .offset(y: -NowPlayingGrabber.portraitRaise)
                        stage(side: min(320, geometry.size.width - 56))
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if !overlaysLyricsControls {
                            controls.padding(.horizontal, 16).padding(.top, 12)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if overlaysLyricsControls {
                            controls
                                .padding(.horizontal, 16)
                                .padding(.top, 12)
                                .onGeometryChange(for: CGFloat.self) {
                                    $0.size.height
                                } action: {
                                    controlsHeight = $0
                                }
                                .opacity(controlsAreHidden ? 0 : 1)
                                .offset(
                                    y: controlsAreHidden && !reduceMotion
                                        ? controlsHeight + geometry.safeAreaInsets.bottom + 16 : 0
                                )
                                .animation(
                                    reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel,
                                    value: controlsAreHidden
                                )
                                .allowsHitTesting(!controlsAreHidden)
                                .accessibilityHidden(controlsAreHidden)
                        }
                    }
                    .overlay(alignment: .bottom) { debugTimingBar }
                }
            }
            .overlay(alignment: .bottom) {
                if mode == .lyrics, !isPadDevice {
                    NowPlayingControlsHandle(
                        isShown: controlsAreHidden, travel: controlsHeight + geometry.safeAreaInsets.bottom + 16,
                        bottomInset: geometry.safeAreaInsets.bottom, color: palette.primaryText,
                        onShowControls: showLandscapeControls
                    )
                }
            }
            #if DEBUG
            // `-SongbirdDebugPanelToggle`: hides and shows the panel every 2.5 s as the player does, to record the
            // handle and the lyric buttons riding it.
            .task {
                guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugPanelToggle") else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(2500)) } catch { return }
                    withAnimation(reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel) {
                        controlsAreHidden.toggle()
                    }
                }
            }
            #endif
            .simultaneousGesture(
                DragGesture(minimumDistance: 30).onEnded { value in
                    guard controlsAreHidden, mode == .lyrics,
                        value.startLocation.y >= geometry.size.height - 44,
                        -value.translation.height >= 30,
                        -value.translation.height > abs(value.translation.width)
                    else { return }
                    showLandscapeControls()
                }
            )
        }
        .environment(\.lyricsArtworkPalette, palette)
        .environment(\.nowPlayingScrubPreview, scrubPreview)
        .foregroundStyle(palette.primaryText)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showsTimer) {
            SleepTimerContent(
                timer: timer, color: palette.primaryText, background: palette.background,
                canEndAlbum: true, supportsFade: false,
                onMinutes: { timer = SleepTimer(end: .date(.now.addingTimeInterval(Double($0) * 60)), minutes: $0) },
                onEndOfTrack: { timer = SleepTimer(end: .endOfTrack) },
                onEndOfAlbum: { timer = SleepTimer(end: .endOfAlbum) },
                onCancel: { timer = nil }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(palette.background)
        }
        .task {
            guard lyricsLoadingTime > 0 else { return }
            try? await Task.sleep(for: .seconds(lyricsLoadingTime))
            lyricsAreLoading = false
        }
        .task {
            guard revealsLyricsAfterOpening else { return }
            guard !isPadDevice, verticalSizeClass != .compact, mode == .lyrics else {
                lyricsAreMounted = true
                lyricsReveal = .immediate
                return
            }
            let isReady = await LyricsReveal.afterOpening {
                guard mode == .lyrics, !lyricsAreMounted else { return false }
                lyricsAreMounted = true
                return true
            }
            guard isReady, !Task.isCancelled, mode == .lyrics, lyricsReveal.animates else { return }
            lyricsReveal = LyricsReveal(isShown: true, animatesOnMount: true)
        }
        .onChange(of: mode) {
            guard revealsLyricsAfterOpening else { return }
            lyricsAreMounted = true
            lyricsReveal = .immediate
        }
    }

    private func landscapeStage(size: CGSize) -> some View {
        let side = min(300, max(1, size.height - 68), max(1, (size.width - 72) * 0.44))
        let scrollsColumn = dynamicTypeSize >= .xxLarge
        return VStack(spacing: 0) {
            NowPlayingGrabber(color: palette.primaryText, dismiss: { dismiss() })
                .padding(.top, -5)
            HStack(alignment: .center, spacing: landscapeCoverIsHidden ? 0 : 24) {
                NowPlayingArtworkView(
                    track: song.track, detail: NowPlayingPreviewData.detail,
                    lyrics: NowPlayingPreviewData.lyrics, isLoading: false,
                    palette: palette, showsNotes: $showsNotes, side: side
                )
                .cover(side: side)
                .offset(x: landscapeCoverIsHidden ? -side - 48 : 0)
                .frame(width: landscapeCoverIsHidden ? 0 : side)
                .allowsHitTesting(!landscapeCoverIsHidden)
                .accessibilityHidden(landscapeCoverIsHidden)
                if mode == .artwork || scrollsColumn {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            landscapeHeader
                            if mode == .artwork {
                                NowPlayingMetadata(
                                    track: song.track, detail: NowPlayingPreviewData.detail, albumTrackCount: 12,
                                    color: palette.primaryText)
                            } else {
                                landscapePane(overlayHeight: 0)
                                    .frame(height: max(350, size.height))
                            }
                            if !controlsAreHidden { controls }
                        }
                        .padding(.bottom, 16)
                    }
                    .scrollIndicators(.hidden)
                } else {
                    VStack(spacing: 12) {
                        landscapeHeader
                        landscapePane(overlayHeight: controlsAreHidden ? 0 : controlsHeight)
                            .overlay(alignment: .bottom) {
                                if !controlsAreHidden {
                                    controls
                                        .onGeometryChange(for: CGFloat.self) {
                                            $0.size.height
                                        } action: {
                                            controlsHeight = $0
                                        }
                                }
                            }
                    }
                }
            }
            .padding(.horizontal, 24)
        }
        .animation(NowPlayingTransition.panel, value: landscapeCoverIsHidden)
    }

    private var landscapeHeader: some View {
        NowPlayingTrackHeader(
            track: song.track, detail: NowPlayingPreviewData.detail, compact: landscapeCoverIsHidden,
            isFavorite: isFavorite, favoriteIsUpdating: false, palette: palette,
            onFavorite: { isFavorite.toggle() }, includesArtwork: landscapeCoverIsHidden,
            onArtwork: showLandscapeControls, artworkSide: 52, usesStaticArtwork: landscapeCoverIsHidden
        ) { EmptyView() }
    }

    @ViewBuilder
    private func landscapePane(overlayHeight: CGFloat) -> some View {
        if mode == .queue {
            stage(side: 0)
                .padding(.bottom, overlayHeight)
        } else {
            NowPlayingLyricsContent(
                lyrics: NowPlayingPreviewData.lyrics, position: position, isLoading: false,
                color: palette.primaryText, onSeek: { position = $0 },
                onEmptySpaceTap: showLandscapeControls,
                controlsOverlayHeight: overlayHeight
            )
        }
    }

    private func showLandscapeControls() {
        controlsAreHidden = false
        landscapeCoverIsHidden = false
    }

    @ViewBuilder
    private func stage(side: CGFloat) -> some View {
        switch mode {
        case .lyrics:
            VStack(spacing: 30) {
                header(compact: true)
                Group {
                    if lyricsAreMounted {
                        NowPlayingLyricsContent(
                            lyrics: lyricsAreLoading ? nil : NowPlayingPreviewData.lyrics, position: position,
                            isLoading: lyricsAreLoading,
                            color: palette.primaryText, onSeek: { position = $0 },
                            onEmptySpaceTap: {
                                if overlaysLyricsControls { controlsAreHidden.toggle() }
                            },
                            controlsOverlayHeight: overlaysLyricsControls && !controlsAreHidden ? controlsHeight : 0,
                            reveal: lyricsReveal
                        )
                    } else {
                        Color.clear
                    }
                }
                .frame(minHeight: dynamicTypeSize.isAccessibilitySize ? 260 : nil, maxHeight: .infinity)
            }
            .padding(.horizontal, 24)
            .padding(.top, -3)
        case .artwork:
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    NowPlayingArtworkView(
                        track: song.track, detail: NowPlayingPreviewData.detail, lyrics: NowPlayingPreviewData.lyrics,
                        isLoading: false, palette: palette, showsNotes: $showsNotes, side: side)
                    header(compact: false)
                        .padding(.top, showsNotes ? 14 : 26)
                    if !showsNotes {
                        NowPlayingMetadata(
                            track: song.track, detail: NowPlayingPreviewData.detail, albumTrackCount: 12,
                            color: palette.primaryText
                        )
                        .padding(.top, 10)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 30)
            }
        case .queue:
            QueueContent(
                queue: queue, color: palette.primaryText, background: palette.background,
                onJump: { queue.jump(to: $0) }, onRemove: { queue.remove([$0]) },
                onMove: { queue.move($0, to: $1, at: $2) }, onClear: { queue.clear($0) },
                onShuffle: { queue.setShuffle($0) }, onRepeat: { queue.setRepeat($0) },
                onAutoplay: { queue.setAutoplay($0) }
            )
            .frame(minHeight: dynamicTypeSize.isAccessibilitySize ? 500 : nil)
        }
    }

    private func header(compact: Bool) -> some View {
        NowPlayingTrackHeader(
            track: song.track, detail: NowPlayingPreviewData.detail, compact: compact,
            isFavorite: isFavorite, favoriteIsUpdating: false, showsNotes: showsNotes,
            palette: palette, onFavorite: { isFavorite.toggle() },
            onMore: {
                mode = .artwork
                showsNotes.toggle()
            }
        )
    }

    private var controls: some View {
        NowPlayingControls(
            playbackID: queue.current?.id, position: position, duration: song.track.duration,
            quality: NowPlayingPreviewData.detail.quality, isPlaying: isPlaying,
            canGoNext: true, showsLyrics: mode == .lyrics, showsQueue: mode == .queue,
            nextTrack: queue.peekNext(), context: queue.playingNext.isEmpty ? queue.context : nil, sleepTimer: timer,
            palette: palette,
            onSeek: { position = $0 }, onPrevious: { position = 0 },
            onTogglePlayPause: { isPlaying.toggle() }, onNext: { queue.advance(userInitiated: true) },
            onToggleLyrics: {
                mode = mode == .lyrics ? .artwork : .lyrics
                showLandscapeControls()
            },
            onToggleQueue: {
                mode = mode == .queue ? .lyrics : .queue
                showLandscapeControls()
            }, onSleepTimer: { showsTimer = true },
            onHideControls: {
                if overlaysLyricsControls || (verticalSizeClass == .compact && !isPadDevice) {
                    controlsAreHidden = true
                    if verticalSizeClass == .compact { landscapeCoverIsHidden = true }
                }
            },
            onPanelSwipe: {
                controlsAreHidden = true
                if verticalSizeClass == .compact, !isPadDevice { landscapeCoverIsHidden = true }
            }, track: song.track
        )
    }
}

#Preview("Now Playing · Lyrics") {
    NowPlayingPreview(mode: .lyrics)
}

#Preview("Now Playing · Artwork") {
    NowPlayingPreview(mode: .artwork)
}

#Preview("Now Playing · Liner notes") {
    NowPlayingPreview(mode: .artwork, showsNotes: true)
}

#Preview("Now Playing · Queue") {
    NowPlayingPreview(mode: .queue)
}

#Preview("Now Playing · Accessibility") {
    NowPlayingPreview(mode: .artwork, showsNotes: true)
        .dynamicTypeSize(.accessibility5)
}

#Preview("Now Playing · iPhone landscape lyrics", traits: .fixedLayout(width: 844, height: 390)) {
    NowPlayingPreview(mode: .lyrics)
        .environment(\.verticalSizeClass, .compact)
        .environment(\.isPadDevice, false)
}

#Preview("Now Playing · iPhone landscape artwork", traits: .fixedLayout(width: 844, height: 390)) {
    NowPlayingPreview(mode: .artwork)
        .environment(\.verticalSizeClass, .compact)
        .environment(\.isPadDevice, false)
}

#Preview("Now Playing · iPhone landscape notes", traits: .fixedLayout(width: 844, height: 390)) {
    NowPlayingPreview(mode: .artwork, showsNotes: true)
        .environment(\.verticalSizeClass, .compact)
        .environment(\.isPadDevice, false)
}

#Preview("Now Playing · iPhone landscape queue", traits: .fixedLayout(width: 844, height: 390)) {
    NowPlayingPreview(mode: .queue)
        .environment(\.verticalSizeClass, .compact)
        .environment(\.isPadDevice, false)
}

#Preview("Now Playing · Full-width landscape lyrics", traits: .fixedLayout(width: 844, height: 390)) {
    NowPlayingPreview(mode: .lyrics, hidesControls: true)
        .environment(\.verticalSizeClass, .compact)
        .environment(\.isPadDevice, false)
}

#Preview("Now Playing · Landscape large text", traits: .fixedLayout(width: 667, height: 375)) {
    NowPlayingPreview(mode: .lyrics)
        .environment(\.verticalSizeClass, .compact)
        .environment(\.isPadDevice, false)
        .dynamicTypeSize(.xxxLarge)
}

#Preview("Now Playing · Landscape accessibility", traits: .fixedLayout(width: 844, height: 390)) {
    NowPlayingPreview(mode: .lyrics)
        .environment(\.verticalSizeClass, .compact)
        .environment(\.isPadDevice, false)
        .dynamicTypeSize(.accessibility5)
}

#Preview("Now Playing · Slide Over", traits: .fixedLayout(width: 390, height: 844)) {
    NowPlayingPreview(mode: .lyrics)
        .environment(\.usesTabletLayout, false)
}

#Preview("Sleep timer") {
    SleepTimerContent(
        timer: SleepTimer(end: .date(.now.addingTimeInterval(1_421)), minutes: 30),
        color: NowPlayingPreviewData.palette.primaryText, background: NowPlayingPreviewData.palette.background,
        canEndAlbum: true, supportsFade: false,
        onMinutes: { _ in }, onEndOfTrack: {}, onEndOfAlbum: {}, onCancel: {}
    )
    .background(NowPlayingPreviewData.palette.background)
    .preferredColorScheme(.dark)
}

#Preview("Sleep timer · Light and accessible") {
    SleepTimerContent(
        timer: SleepTimer(end: .endOfAlbum), color: .primary, background: Color(.systemBackground),
        canEndAlbum: true, supportsFade: false,
        onMinutes: { _ in }, onEndOfTrack: {}, onEndOfAlbum: {}, onCancel: {}
    )
    .background(Color(.systemBackground))
    .dynamicTypeSize(.accessibility5)
    .preferredColorScheme(.light)
}

#if DEBUG
#Preview("Now Playing · Held note") {
    DebugFixtureScreen(route: UITestSupport.Route(value: "fixture-held"))
}

#Preview("Now Playing · Opening lyrics") {
    DebugFixtureScreen(route: UITestSupport.Route(value: "fixture-open"))
}

#Preview("Now Playing · Translations") {
    DebugFixtureScreen(route: UITestSupport.Route(value: "fixture-translate"))
        .environment(\.lyricsUsesFakeTranslations, true)
}

#Preview("Up next · Repeated skips") {
    DebugQueueSkipsScreen()
}

#Preview("Up next · Earlier queues") {
    DebugQueueSkipsScreen(followsCover: true, earlierQueues: .samples)
}

/// Exercises the production presentation with a real queue, without audio or a server session.
private struct DebugQueueSkipsScreen: View {
    /// `fixture-queue-card`: the field behind the page follows the playing song's cover, as in the player, and a
    /// song changes every few seconds, so the next-song card and the change into its song can be watched with no
    /// server. The covers are far apart in color.
    var followsCover = false
    /// `fixture-queue-card:quick`: four songs on and four back, half a second apart.
    var isQuick = false
    /// `fixture-queue-card:earlier`: the song stays, and the clock beside Autoplay has queues to bring back.
    var earlierQueues: [EarlierQueue] = []
    @State private var coverColors: ArtworkPalette?
    @State private var queue = Self.makeQueue()
    @State private var presentation = QueuePresentation()
    @State private var isFavorite = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dismiss) private var dismiss
    private let palette = ArtworkPalette.nowPlayingFallback

    var body: some View {
        VStack(spacing: 14) {
            NowPlayingGrabber(color: palette.primaryText, dismiss: { dismiss() })
            if !NowPlayingDebugSkip.skips("header"), let entry = presentation.queue?.current ?? queue.current {
                NowPlayingQueueHeader(
                    track: entry.track, entryID: entry.id, presentation: presentation,
                    detail: nil, palette: palette, isFavorite: isFavorite,
                    favoriteLabel: isFavorite ? "Unlove" : "Love", favoriteIsUpdating: false,
                    keep: nil, tablet: false, includesArtwork: true, onArtwork: {},
                    onFavorite: { isFavorite.toggle() }, onArtist: nil, onAlbum: nil
                ) { EmptyView() }
                .padding(.horizontal, 24)
            }
            // `-SongbirdDebugSkip queue,controls,header,background` measures what each part of a skip costs.
            if NowPlayingDebugSkip.skips("queue") {
                Spacer()
            } else {
                QueueContent(
                    queue: queue, color: palette.primaryText, background: palette.background,
                    onJump: { queue.jump(to: $0) }, onRemove: { queue.remove([$0]) },
                    onMove: { queue.move($0, to: $1, at: $2) }, onClear: { queue.clear($0) },
                    onShuffle: { queue.setShuffle($0) }, onRepeat: { queue.setRepeat($0) },
                    onAutoplay: { queue.setAutoplay($0) }, earlierQueues: earlierQueues, presentation: presentation,
                    showsNextCard: followsCover
                )
            }
            if !NowPlayingDebugSkip.skips("controls") {
                NowPlayingControls(
                    playbackID: queue.current?.id, position: 96, duration: queue.current?.track.duration,
                    quality: nil, isPlaying: true, canGoNext: queue.peekNext() != nil,
                    showsLyrics: false, showsQueue: true, nextTrack: queue.peekNext(),
                    context: nil, sleepTimer: nil, palette: palette,
                    onSeek: { _ in }, onPrevious: { queue.previous() }, onTogglePlayPause: {},
                    onNext: { queue.advance(userInitiated: true) }, onToggleLyrics: {},
                    onToggleQueue: {}, onSleepTimer: {}, track: queue.current?.track
                )
                .padding(.horizontal, 16)
            }
        }
        .background {
            if followsCover {
                AmbientBackground(
                    artworkURL: queue.current?.track.artworkURL, palette: coverColors ?? palette, dimming: 0.10,
                    place: .shared, cardInFront: .upNext, song: queue.current?.id,
                    nextSong: queue.nextEntry?.id
                )
            } else if !NowPlayingDebugSkip.skips("background") {
                NowPlayingBackground(palette: palette)
            }
        }
        .foregroundStyle(palette.primaryText)
        .preferredColorScheme(.dark)
        .modifier(
            QueuePresentationSync(
                presentation: presentation, queue: queue, isPresented: true, reduceMotion: reduceMotion)
        )
        .task(id: followsCover ? queue.current?.track.artworkURL : nil) {
            guard followsCover, let loaded = await ArtworkPalette.load(from: queue.current?.track.artworkURL) else {
                return
            }
            coverColors = loaded.nowPlaying
        }
        .task {
            let urls = await Self.prepareArtwork(vivid: followsCover)
            guard !Task.isCancelled else { return }
            // Warm both visible sizes before recording; all later skips use the production memory cache.
            for url in urls {
                _ = try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: Int(42 * displayScale))
                _ = try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: Int(56 * displayScale))
            }
            guard !Task.isCancelled else { return }
            let prepared = Self.makeQueue(artworkURLs: urls)
            presentation.update(prepared, isPresented: false, reduceMotion: reduceMotion)
            queue = prepared
            guard earlierQueues.isEmpty else { return }
            var step = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(pause(after: step))) } catch { return }
                guard !Task.isCancelled else { return }
                let forward = isQuick ? step % 8 < 4 : followsCover ? step % 5 < 4 : step % 4 < 2
                DebugHitchProbe.mark("queue skip \(step + 1) \(forward ? "next" : "previous")")
                if forward { queue.advance(userInitiated: true) } else { queue.previous() }
                step += 1
            }
        }
    }

    private func pause(after step: Int) -> Int {
        if isQuick { return step.isMultiple(of: 4) ? 2_500 : 500 }
        return followsCover ? 5_000 : 1_200
    }

    private static func makeQueue(artworkURLs: [URL] = []) -> PlayQueue {
        func track(_ index: Int, _ title: String, _ artist: String) -> PlayableTrack {
            PlayableTrack(
                id: "queue-skip-\(index)", title: title, artist: artist, album: "Paper Moons", duration: 252,
                artworkURL: artworkURLs.indices.contains(index) ? artworkURLs[index] : nil
            )
        }
        var queue = PlayQueue()
        queue.start(
            [
                track(0, "Two Moons Over Ohio", "Juno Reyes & Ada Mirren"),
                track(1, "Paper Moons", "Juno Reyes"),
                track(2, "Cartographer", "Juno Reyes"),
                track(3, "The Long Way Home", "Ada Mirren"),
                track(4, "Low Lanterns", "The Lantern Choir"),
            ], context: QueueContext(kind: .album, title: "Paper Moons"))
        queue.playLast([
            track(5, "Northern Lights", "Ada Mirren"),
            track(6, "Ember Season", "The Lantern Choir"),
            track(7, "Half Moon Bay", "The Tidelines"),
        ])
        queue.appendAutoplay([
            track(8, "Afterglow", "Ada Mirren"),
            track(9, "Evening Tide", "The Tidelines"),
            track(10, "County Line", "Juno Reyes"),
        ])
        return queue
    }

    /// Seeds small, distinct covers using the artwork disk cache's URL hash and file extension.
    /// This fixture stays offline while exercising the same image decoding and reuse as playback.
    nonisolated private static func prepareArtwork(vivid: Bool = false) async -> [URL] {
        await Task.detached(priority: .utility) {
            guard
                let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
                    .first?.appendingPathComponent("Artwork", isDirectory: true)
            else { return [URL]() }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var urls: [URL] = []
                for index in 0..<11 {
                    try Task.checkCancellation()
                    guard
                        let url = URL(string: "https://queue-fixtures.invalid/\(vivid ? "vivid" : "covers")/\(index)"),
                        let context = CGContext(
                            data: nil, width: 192, height: 192, bitsPerComponent: 8, bytesPerRow: 192 * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                        )
                    else { return [] }
                    let hue = CGFloat(index) / 11
                    if vivid {
                        // Neighbours far apart on the color wheel, so a change of song is a change of color.
                        let ground = UIColor(
                            hue: (CGFloat(index) * 0.37).truncatingRemainder(dividingBy: 1), saturation: 0.75,
                            brightness: 0.7, alpha: 1)
                        context.setFillColor(ground.cgColor)
                    } else {
                        context.setFillColor(
                            CGColor(red: 0.2 + 0.5 * hue, green: 0.1 + 0.3 * (1 - hue), blue: 0.35, alpha: 1))
                    }
                    context.fill(CGRect(x: 0, y: 0, width: 192, height: 192))
                    if vivid {
                        let sun = UIColor(
                            hue: (CGFloat(index) * 0.37 + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.5,
                            brightness: 1, alpha: 1)
                        context.setFillColor(sun.cgColor)
                    } else {
                        context.setFillColor(CGColor(red: 1, green: 0.7, blue: 0.4 + 0.4 * hue, alpha: 1))
                    }
                    context.fillEllipse(in: CGRect(x: CGFloat(12 + index * 7), y: 20, width: 82, height: 82))
                    context.setFillColor(CGColor(gray: 0.08, alpha: 1))
                    context.fill(CGRect(x: 0, y: CGFloat(135 - index * 3), width: 192, height: 70))
                    guard let image = context.makeImage() else { return [] }
                    guard try DebugArtworkFile.write(image, for: url, in: directory) else { return [] }
                    urls.append(url)
                }
                return urls
            } catch {
                return []
            }
        }.value
    }
}

enum DebugArtworkFile {
    /// Puts a picture where the artwork disk cache looks for the one at `url`.
    static func write(_ image: CGImage, for url: URL, in directory: URL) throws -> Bool {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        try (data as Data).write(
            to: directory.appendingPathComponent(hash).appendingPathExtension("artwork"), options: .atomic)
        return true
    }

    /// A made-up cover with detail down to its lower edge: hills under a low sun, in the evening or, `pale`, in snow.
    static func landscape(pale: Bool) -> URL? {
        guard let url = URL(string: "https://queue-fixtures.invalid/landscape/\(pale ? "pale" : "evening")"),
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }
        let side: CGFloat = 900
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image {
            context in
            let sky: [UIColor] =
                pale
                ? [
                    .init(red: 0.93, green: 0.95, blue: 0.97, alpha: 1),
                    .init(red: 0.99, green: 0.96, blue: 0.93, alpha: 1),
                ]
                : [
                    .init(red: 0.12, green: 0.2, blue: 0.42, alpha: 1),
                    .init(red: 0.96, green: 0.55, blue: 0.36, alpha: 1),
                ]
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sky.map(\.cgColor) as CFArray, locations: [0, 0.7])
            if let gradient {
                context.cgContext.drawLinearGradient(
                    gradient, start: .zero, end: CGPoint(x: 0, y: side), options: .drawsAfterEndLocation)
            }
            UIColor(red: 1, green: 0.86, blue: 0.6, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 520, y: 330, width: 190, height: 190))
            for hill in 0..<5 {
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: side))
                for x in stride(from: CGFloat(0), through: side, by: 6) {
                    let row = CGFloat(hill)
                    let wave = sin(x / (150 - row * 14) + row * 1.9) * (46 - row * 4) + sin(x / 37 + row) * 7
                    path.addLine(to: CGPoint(x: x, y: 500 + row * 82 + wave))
                }
                path.addLine(to: CGPoint(x: side, y: side))
                let shade = CGFloat(hill) / 4
                (pale
                    ? UIColor(white: 0.9 - shade * 0.22, alpha: 1)
                    : UIColor(hue: 0.68 + shade * 0.12, saturation: 0.55, brightness: 0.5 - shade * 0.36, alpha: 1))
                    .setFill()
                path.fill()
            }
        }
        let directory = caches.appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let image = picture.cgImage, (try? write(image, for: url, in: directory)) == true else { return nil }
        return url
    }
}

/// Presents fixture lyrics with the app's full-screen cover and mini-player zoom, without a playback session.
private struct DebugOpeningNowPlayingScreen: View {
    let position: TimeInterval
    @Namespace private var nowPlayingNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsNowPlaying = false
    @State private var hasPresentedAutomatically = false

    var body: some View {
        Color(.systemBackground)
            .ignoresSafeArea()
            .safeAreaInset(edge: .bottom) {
                Button {
                    showsNowPlaying = true
                } label: {
                    HStack(spacing: 12) {
                        ArtworkImage(url: NowPlayingPreviewData.song.track.artworkURL, cornerRadius: 8)
                            .frame(width: 44, height: 44)
                            .matchedTransitionSource(id: NowPlayingTransition.coverID, in: nowPlayingNamespace)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(NowPlayingPreviewData.song.track.title)
                                .font(.subheadline.weight(.semibold))
                            Text(NowPlayingPreviewData.song.track.artist)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                            .accessibilityHidden(true)
                    }
                    .padding(12)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Open Now Playing, \(NowPlayingPreviewData.song.track.title)")
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            .fullScreenCover(isPresented: $showsNowPlaying) {
                if reduceMotion {
                    nowPlaying
                } else {
                    nowPlaying
                        .navigationTransition(.zoom(sourceID: NowPlayingTransition.coverID, in: nowPlayingNamespace))
                }
            }
            .task {
                guard !hasPresentedAutomatically else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled else { return }
                hasPresentedAutomatically = true
                showsNowPlaying = true
            }
    }

    private var nowPlaying: some View {
        NowPlayingPreview(mode: .lyrics, position: position, revealsLyricsAfterOpening: true)
            .environment(PlayerController?.none)
    }
}

/// `-SongbirdDebugAudioLevels` feeds the fixture screens a steady 120 BPM kick, with a slow swing between quiet
/// and loud passages, so the beat response can be recorded on the simulator without audio.
@MainActor
final class DebugBeatLevels: AmbientLevelSource {
    static let shared = DebugBeatLevels()
    static var requested: DebugBeatLevels? {
        ProcessInfo.processInfo.arguments.contains("-SongbirdDebugAudioLevels") ? shared : nil
    }

    private init() {
        NowPlayingBeatLevels.applyColorsSetting()
    }

    func ambientLevels(at time: TimeInterval) -> AmbientLevels? {
        let beat = 0.5
        let count = (time / beat).rounded(.down)
        // Every fourth beat lands a little harder.
        let accent = Int(count) % 4 == 0 ? 1 : 0.75
        let pulse = Double(AudioLevels.pulse(secondsAfterHit: time - count * beat)) * accent
        let loudness = 0.6 + 0.3 * sin(time * 2 * .pi / 16)
        return AmbientLevels(loudness: loudness, bass: 0.35 + 0.35 * pulse, pulse: pulse)
    }

    func beginAmbientLevels() {}
    func endAmbientLevels() {}
}

/// Preview-data screens the simulator tour can open without a server, to inspect Now Playing on a device.
/// fixture-stage: the phone's player without a server. The query is one or more of `full`, `queue`, `notes`,
/// and sideways `panel` for the layout with the controls under the cover, `under` for only the controls there, `right`
/// for the cover on that side and `arrange` for the page being arranged, joined by hyphens; `-SongbirdDebugStageDrags`
/// pulls and turns the pieces by itself.
/// On an iPad held sideways `narrow` is a window with room for only part of the bar's row, `name` a song with a long
/// name, `timer` a running sleep timer, and `silent` a server without lyrics.
/// `away` has the bar with the buttons put away. `long` queues forty more songs, and `moves` goes to the next song every four seconds. `plain` has lyrics without
/// times, `none` has no lyrics, and `tiny` has them at their smallest sideways. `translate` has lyrics in another
/// language. `cover` and `pale` give the song a picture, and the page its colors. `karaoke` has its mixer, open with
/// `-SongbirdDebugKaraokeUIOpen`.
/// For LRCLIB: `none-offer` is the first song without lyrics while it is off, `none-back` a song the listener took its
/// lyrics off, and `none-late` gets them two seconds after the page said that there are none. `lrclib` has its lyrics,
/// with `line` or `plain` for ones without word times.
private struct DebugStageScreen: View {
    let options: Set<String>
    @State private var size: NowPlayingStageSize
    @State private var showsQueue: Bool
    @State private var showsNotes: Bool
    @State private var sideways: NowPlayingSidewaysSettings
    @State private var isArranging: Bool
    @State private var barIsAway: Bool
    @State private var isPlaying = true
    @State private var isFavorite = false
    @State private var offer: LrclibOffer?
    @State private var usesLrclib = true
    @State private var lyricsAreLate: Bool
    @State private var queue = NowPlayingPreviewData.queue
    @State private var look = NowPlayingStageLook()
    @State private var paneButtons = LyricsPaneButtonsSlot()
    @State private var swipe = NowPlayingSongSwipe()
    @State private var presentation = QueuePresentation()
    @State private var nameHeight: CGFloat = 51
    @State private var nameWidth: CGFloat?
    @State private var controlsHeight: CGFloat = 104
    @Environment(\.lyricsKaraokeControls) private var karaokeControls
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var palette = NowPlayingPreviewData.palette
    @State private var song = NowPlayingPreviewData.song

    private static let isPad = UIDevice.current.userInterfaceIdiom == .pad

    init(query: String) {
        let options = Set(query.split(separator: "-").map(String.init))
        self.options = options
        sleepTimer =
            options.contains("timer") ? SleepTimer(end: .date(.now.addingTimeInterval(1_421)), minutes: 30) : nil
        _size = State(initialValue: options.contains("full") ? .full : .half)
        _showsQueue = State(initialValue: options.contains("queue"))
        _showsNotes = State(initialValue: options.contains("notes"))
        let ready: NowPlayingReadyLayout = options.contains("panel") ? .sidePanel : .balanced
        var sideways = ready.layout(isTablet: Self.isPad)
        if options.contains("right") { sideways.coverIsLeading = false }
        if options.contains("under") { sideways.controls = .underCover }
        if options.contains("tiny") { sideways.lyricsSize = NowPlayingSidewaysSettings.lyricsSizes.lowerBound }
        _sideways = State(initialValue: NowPlayingSidewaysSettings(layout: sideways))
        _isArranging = State(initialValue: false)
        _barIsAway = State(initialValue: options.contains("away"))
        _offer = State(
            initialValue: options.contains("offer") ? .switchOn : options.contains("back") ? .bringBack : nil)
        _lyricsAreLate = State(initialValue: options.contains("late"))
        var queue = NowPlayingPreviewData.queue
        if options.contains("long") {
            queue.appendToContext(
                (1...40).map { PlayableTrack(id: "later-\($0)", title: "Later song \($0)", artist: "Juno Reyes") })
        }
        _queue = State(initialValue: queue)
        if options.contains("name") {
            var song = NowPlayingPreviewData.song
            song.track.title = "Two Moons Over Ohio and Every Quiet Road Between Them"
            song.track.artist = "Juno Reyes, The Paper Lanterns, Marlow Finch"
            _song = State(initialValue: song)
        }
    }

    private var lyrics: Lyrics? {
        if options.contains("late") { return lyricsAreLate ? nil : lrclibLyrics }
        if options.contains("lrclib") { return usesLrclib ? lrclibLyrics : NowPlayingPreviewData.plainLyrics }
        if options.contains("none") { return nil }
        if options.contains("translate") { return NowPlayingPreviewData.translationLyrics }
        return options.contains("plain") ? NowPlayingPreviewData.plainLyrics : NowPlayingPreviewData.lyrics
    }

    private var lrclibLyrics: Lyrics {
        var lyrics = options.contains("plain") ? NowPlayingPreviewData.plainLyrics : NowPlayingPreviewData.lyrics
        if options.contains("line") {
            lyrics.timing = .line
            for index in lyrics.lines.indices { lyrics.lines[index].words = [] }
        }
        lyrics.sourceName = Lyrics.lrclibName
        return lyrics
    }

    private var isSideways: Bool { verticalSizeClass == .compact || isTablet }
    private var isTablet: Bool { Self.isPad && horizontalSizeClass == .regular }

    var body: some View {
        GeometryReader { proxy in
            let bottom = proxy.safeAreaInsets.bottom
            let page = CGSize(width: proxy.size.width, height: proxy.size.height + bottom)
            let geometry = NowPlayingStageGeometry(
                size: options.contains("narrow")
                    ? CGSize(width: min(760, page.width), height: min(700, page.height)) : page,
                bottomInset: bottom,
                isSideways: isSideways, nameHeight: nameHeight, controlsHeight: controlsHeight,
                smallButtonCount: shownSmallButtons(isSideways: isSideways).count,
                sidewaysLayout: sideways.layout, isTablet: isTablet, nameWidth: nameWidth,
                hasLyricsButton: supportsLyrics, sleepTimerRuns: sleepTimer != nil)
            ZStack(alignment: .top) {
                palette.background.ignoresSafeArea()
                // The page's own moving colors: one flat color would hide a piece that doesn't go with them.
                if song.track.artworkURL != nil {
                    AmbientBackground(
                        artworkURL: song.track.artworkURL, palette: palette, isPlaying: isPlaying, dimming: 0.09,
                        legibilityRegion: CGRect(x: 0, y: 0.14, width: 1, height: 0.86))
                }
                stage(geometry)
                    .modifier(
                        NowPlayingArranging(
                            isOn: isArranging, settings: $sideways, geometry: geometry,
                            smallButtonCount: smallButtons.count, track: song.track, palette: palette,
                            onDone: { withAnimation(.smooth(duration: 0.4)) { isArranging = false } })
                    )
                    .onChange(of: sideways.hidesCover) { size = sideways.hidesCover ? .full : .half }
                    .onChange(of: size) { if size == .full { showsNotes = false } }
                if let karaokeControls {
                    NowPlayingStageMixer(
                        controls: karaokeControls, foreground: palette.primaryText,
                        pane: geometry.placement(size).pane, geometry: geometry)
                }
                NowPlayingGrabber(color: palette.primaryText, dismiss: {})
                    .padding(.top, -5)
                    .offset(y: isSideways ? -8 : -NowPlayingGrabber.portraitRaise)
                NowPlayingControlsHandle(
                    isShown: barIsAway && !isSideways && !showsQueue, travel: 36, bottomInset: bottom,
                    color: palette.primaryText, onShowControls: { barIsAway = false })
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .environment(\.lyricsArtworkPalette, palette)
        .environment(swipe)
        .foregroundStyle(palette.primaryText)
        .preferredColorScheme(.dark)
        .task {
            guard options.contains("cover") || options.contains("pale"),
                let url = DebugArtworkFile.landscape(pale: options.contains("pale"))
            else { return }
            song.track.artworkURL = url
            if let colors = await ArtworkPalette.load(from: url) { palette = colors.nowPlaying }
        }
        .task {
            // From the page at rest, as a hold on it does.
            guard options.contains("arrange"), (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            withAnimation(.smooth(duration: 0.4)) { isArranging = true }
        }
        .task {
            guard lyricsAreLate, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            lyricsAreLate = false
        }
        .task {
            guard options.contains("moves") else { return }
            while (try? await Task.sleep(for: .seconds(4))) != nil { queue.advance(userInitiated: false) }
        }
    }

    private var smallButtons: [NowPlayingSmallButton] {
        supportsLyrics ? [.playOn, .translate, .sleepTimer] : [.playOn, .sleepTimer]
    }
    private func shownSmallButtons(isSideways: Bool) -> [NowPlayingSmallButton] {
        isSideways && sideways.hidesSmallButtons ? [] : smallButtons
    }
    private var supportsLyrics: Bool { !options.contains("silent") }
    private let sleepTimer: SleepTimer?

    private struct ButtonsKey: Equatable {
        let song: PlayableTrack
        let isFavorite: Bool
        let palette: ArtworkPalette
    }

    private struct LyricsKey: Equatable {
        let words: NowPlayingLyricsContent
        let style: LyricsPaneStyle
        let areShown: Bool
    }

    private struct QueueKey: Equatable {
        let queue: PlayQueue
        let palette: ArtworkPalette
    }

    private func stage(_ geometry: NowPlayingStageGeometry) -> some View {
        let placement = geometry.placement(size)
        let page = NowPlayingStagePage(
            showsQueue ? .queue : .lyrics, isSideways: geometry.isSideways, isFull: size == .full, hasLyrics: true)
        let words = NowPlayingLyricsContent(
            lyrics: lyrics, position: 96, isLoading: false, color: palette.primaryText,
            onSeek: { _ in }, onEmptySpaceTap: {}, controlsOverlayHeight: geometry.hiddenLyricsHeight(size),
            withoutLyrics: lyrics == nil
                ? SongWithoutLyrics(
                    track: song.track, detail: NowPlayingPreviewData.detail,
                    next: options.contains("last") ? nil : queue.nextEntry,
                    showsFacts: geometry.isSideways || geometry.isTablet, offer: offer) : nil,
            onSkip: { queue.advance(userInitiated: true) },
            onOffer: { _, _ in withAnimation(.smooth(duration: 0.35)) { offer = nil } })
        let style = LyricsPaneStyle(
            textScale: NowPlayingStageGeometry.lyricsTextScale,
            fadeHeight: NowPlayingStageGeometry.paneFade(placement.pane.height) / placement.lyricsScale,
            centerShift: geometry.lyricsCenterShift(size), mayBeSmall: geometry.isSideways,
            size: placement.pane.size, scale: placement.lyricsScale)
        var onNameWidth: (@MainActor (CGFloat) -> Void)?
        if geometry.isTablet, !geometry.isStacked { onNameWidth = { nameWidth = $0 } }
        return NowPlayingStageHost(
            song: nil,
            state: NowPlayingStageState(
                geometry: geometry, size: page.size, showsQueue: showsQueue, isTurned: showsNotes,
                reduceMotion: reduceMotion, isArranging: isArranging, barIsAway: barIsAway && !showsQueue,
                paneScrolls: showsQueue || lyrics != nil,
                frameColor: palette.primaryText),
            look: look,
            actions: NowPlayingStageActions(
                onSize: resize, onTurn: { showsNotes = $0 }, onCoverShare: { sideways.layout.coverShare = $0 },
                onLyricsSize: { sideways.layout.lyricsSize = $0 },
                onHold: { withAnimation(.smooth(duration: 0.4)) { isArranging = true } },
                onArranged: { withAnimation(.smooth(duration: 0.4)) { isArranging = false } },
                onBarAway: { barIsAway = true }),
            cover: NowPlayingStageCover(
                track: song.track, detail: NowPlayingPreviewData.detail, lyrics: NowPlayingPreviewData.lyrics,
                isLoading: false, palette: palette, showsNotes: showsNotes, isSmall: page.size == .full,
                side: geometry.coverSide, look: look,
                onTap: { if page.size == .full { resize(.half) } else if showsNotes { showsNotes = false } },
                onTurn: { showsNotes.toggle() }
            ),
            name: NowPlayingStageName(
                track: song.track, entryID: nil, presentation: presentation, detail: NowPlayingPreviewData.detail,
                color: palette.primaryText,
                artistMenu: NowPlayingArtistMenu(artist: song.track.artist, limitsLines: true),
                onWidthChange: onNameWidth,
                onHeightChange: { nameHeight = $0 }
            ),
            buttons: NowPlayingStagePiece(key: ButtonsKey(song: song.track, isFavorite: isFavorite, palette: palette)) {
                NowPlayingStageButtons(
                    title: song.track.title, isFavorite: isFavorite, favoriteLabel: "Favorite",
                    favoriteIsUpdating: false, keep: nil, palette: palette, onFavorite: { isFavorite.toggle() },
                    menuItems: { EmptyView() })
            },
            lyrics: NowPlayingStagePiece(key: LyricsKey(words: words, style: style, areShown: !showsQueue)) {
                words
                    .environment(\.lyricsAreOnStage, !showsQueue)
                    .environment(\.lyricsPaneStyle, style)
                    .environment(\.lyricsPaneButtons, paneButtons)
                    .environment(\.lyricsUsesFakeTranslations, options.contains("translate"))
            },
            queue: NowPlayingStagePiece(key: QueueKey(queue: queue, palette: palette)) {
                QueueContent(
                    queue: queue, color: palette.primaryText, background: palette.background,
                    onJump: { queue.jump(to: $0) }, onRemove: { queue.remove([$0]) },
                    onMove: { queue.move($0, to: $1, at: $2) }, onClear: { queue.clear($0) },
                    onShuffle: { queue.setShuffle($0) }, onRepeat: { queue.setRepeat($0) },
                    onAutoplay: { queue.setAutoplay($0) },
                    earlierQueues: options.contains("earlier") ? .samples : [],
                    // The clock stands in the list's own row, as it does in the app.
                    showsNextCard: options.contains("earlier"))
            },
            followButton: NowPlayingStagePiece(key: palette) {
                NowPlayingStageFollowButton(slot: paneButtons, color: palette.primaryText)
            },
            controls: NowPlayingStageControls(
                playbackID: nil, position: 96, duration: song.track.duration,
                quality: NowPlayingPreviewData.detail.quality, isPlaying: isPlaying, canGoNext: true,
                showsLyrics: !showsQueue, showsQueue: showsQueue, supportsLyrics: supportsLyrics,
                hasLyrics: lyrics != nil,
                track: song.track, color: palette.primaryText, look: look,
                liesSideways: geometry.isSideways, onSeek: { _ in }, onPrevious: {},
                onTogglePlayPause: { isPlaying.toggle() }, onNext: { queue.advance(userInitiated: true) },
                onLyrics: { select(queue: false) }, onQueue: { select(queue: true) },
                lrclib: options.contains("lrclib")
                    ? NowPlayingLrclibSwitch(isOn: usesLrclib, change: { usesLrclib = $0 }) : nil,
                onHeightChange: { controlsHeight = $0 }
            ),
            smallButtons: NowPlayingStageSmallButtons(
                shown: shownSmallButtons(isSideways: geometry.isSideways),
                track: song.track, palette: palette, sleepTimer: sleepTimer, showsLyrics: !showsQueue,
                liesSideways: geometry.isSideways, isTablet: geometry.isTablet, slot: paneButtons,
                quality: NowPlayingPreviewData.detail.quality, onSleepTimer: {})
        )
        // As the player hands them on: with an iPad's own values the lyrics began in the middle of the page.
        .environment(\.isPadDevice, false)
        .environment(\.usesTabletLayout, false)
        .environment(\.playerIsWide, geometry.isTablet)
    }

    private func select(queue: Bool) {
        if showsQueue != queue {
            showsQueue = queue
        } else if queue, !isSideways {
            showsQueue = false
        } else {
            resize(size == .full ? .half : .full)
        }
    }

    private func resize(_ new: NowPlayingStageSize) {
        size = new
        if new == .half { barIsAway = false }
        if isSideways { sideways.hidesCover = new == .full } else if new == .half { showsQueue = false }
    }
}

struct DebugFixtureScreen: View {
    let route: UITestSupport.Route

    private static func fixtureLyrics(for name: String) -> Lyrics? {
        switch name {
        case "fixture-duet": NowPlayingPreviewData.duetLyrics
        case "fixture-lyrics-long", "fixture-karaoke-ui": NowPlayingPreviewData.longLyrics
        case "fixture-held": NowPlayingPreviewData.heldLyrics
        case "fixture-translate": NowPlayingPreviewData.translationLyrics
        // A song without lyrics: the mic still shows, and `-SongbirdDebugKaraokeUINeedsSong` holds the no-service note.
        case "fixture-karaoke-nolyrics": Lyrics(timing: .plain, lines: [], sourceName: nil)
        // Unsynced lyrics: the long fixture's words without timing.
        case "fixture-lyrics-plain":
            Lyrics(
                timing: .plain,
                lines: NowPlayingPreviewData.longLyrics.lines.enumerated().map { index, line in
                    LyricLine(id: index, start: nil, end: nil, text: line.text)
                }, sourceName: "your server")
        default: fileLyrics
        }
    }

    /// `-SongbirdDebugLyricsFile <name>`: word-timed lyrics from a JSON file in the app's Caches folder (an array of
    /// `LyricLine`, times in seconds), to see a real song's timing in `fixture-lyrics` without a server. The file is
    /// put there by the script that launches the fixture, so real lyrics stay out of the repository.
    private static var fileLyrics: Lyrics? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-SongbirdDebugLyricsFile"), arguments.indices.contains(flag + 1),
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
            let data = try? Data(contentsOf: caches.appending(path: arguments[flag + 1])),
            let lines = try? JSONDecoder().decode([LyricLine].self, from: data)
        else { return nil }
        return Lyrics(timing: .word, lines: lines, sourceName: "a file")
    }

    var body: some View {
        Group {
            // An optional query sets the playback position, e.g. "fixture-lyrics:118".
            let position =
                TimeInterval(route.query)
                ?? (route.name == "fixture-held" ? 5.5 : route.name == "fixture-karaoke-ui" ? 6 : 96)
            let _ = (NowPlayingPreviewData.fixtureLyrics = Self.fixtureLyrics(for: route.name))
            switch route.name {
            case "fixture-artwork": NowPlayingPreview(mode: .artwork, position: position)
            case "fixture-queue": NowPlayingPreview(mode: .queue, position: position)
            case "fixture-stage":
                if route.query.contains("karaoke") {
                    DebugKaraokeUIScreen { DebugStageScreen(query: route.query) }
                } else {
                    DebugStageScreen(query: route.query)
                }
            case "fixture-short-song": DebugShortSongScreen(length: max(1, TimeInterval(route.query) ?? 7))
            case "fixture-covers":
                if route.query == "jump" { DebugJumpBackInScreen() } else { DebugAlbumsScreen() }
            case "fixture-queue-skips": DebugQueueSkipsScreen()
            case "fixture-queue-card":
                DebugQueueSkipsScreen(
                    followsCover: true, isQuick: route.query == "quick",
                    earlierQueues: route.query == "earlier" ? .samples : [])
            case "fixture-player-bar": DebugPlayerBarScreen(query: route.query)
            case "fixture-open": DebugOpeningNowPlayingScreen(position: position)
            case "fixture-loading": DebugDrivingLoadingScreen()
            case "fixture-driving": DebugDrivingScreen(query: route.query)
            case "fixture-recently-played": NavigationStack { DebugRecentPlaysScreen() }
            case "fixture-lyrics-loading": NowPlayingPreview(mode: .lyrics, position: position, loadsLyricsFor: 2.5)
            case "fixture-held": NowPlayingPreview(mode: .lyrics, position: position)
            case "fixture-translate": NowPlayingPreview(mode: .lyrics, position: position)
            case "fixture-library": LibraryFixtureScreen(query: route.query).preferredColorScheme(.dark)
            case "fixture-library-choice": DebugMusicLibraryChoiceScreen()
            case "fixture-on-device": OnDeviceFixtureScreen()
            case "fixture-on-device-many": OnDeviceFixtureScreen(many: true)
            // Settings › Swipes with its "Try it" row, which swipes like a real row and needs no server.
            case "fixture-swipes": NavigationStack { SongSwipeSettingsView() }.preferredColorScheme(.dark)
            case "fixture-settings": SettingsFixtureScreen()
            case "fixture-song-details": SongDetailsFixtureScreen(isLineTimed: route.query == "line")
            case "fixture-equalizer": EqualizerFixtureScreen().preferredColorScheme(.dark)
            case "fixture-downloads": DownloadsFixtureScreen(query: route.query).preferredColorScheme(.dark)
            case "fixture-scrobbling": ScrobblingFixtureScreen(query: route.query).preferredColorScheme(.dark)
            case "fixture-approve-device": ApproveDeviceFixtureScreen(query: route.query)
            case "fixture-add-songs", "fixture-playlist-end", "fixture-add-to-playlist":
                PlaylistAddingFixtureScreen(route: route.name, query: route.query)
            case "fixture-genres": GenreFilterFixtureScreen(query: route.query)
            case "fixture-search": SearchStartFixtureScreen(query: route.query)
            case "fixture-home": HomeFixtureScreen(showsMadeForYouList: false, query: route.query)
            case "fixture-for-you": ForYouFixtureScreen()
            case "fixture-listening":
                ListeningFixtureScreen(hasError: route.query == "error", opensAtEnd: route.query == "rows")
            case "fixture-made-for-you":
                HomeFixtureScreen(showsMadeForYouList: true, showsPlainMixes: route.query == "plain")
            case "fixture-stems-benchmark": DebugStemsBenchmarkScreen()
            case "fixture-karaoke": DebugKaraokeScreen()
            case "fixture-karaoke-ui", "fixture-karaoke-nolyrics":
                DebugKaraokeUIScreen { NowPlayingPreview(mode: .lyrics, position: position) }
            case "fixture-lyrics-canvas": DebugLyricsCanvasSpike(lyrics: NowPlayingPreviewData.longLyrics)
            case "fixture-lyrics-layers": DebugLyricsLayerSpike(lyrics: NowPlayingPreviewData.longLyrics)
            case "fixture-beat-colors": AmbientBeatColorsBoard(levels: DebugBeatLevels.shared).ignoresSafeArea()
            case "fixture-lyrics-activity": LyricsActivityFixtureScreen(query: route.query)
            case "fixture-lyrics-picture": LyricsPictureFixtureScreen(query: route.query)
            default: NowPlayingPreview(mode: .lyrics, position: position)
            }
        }
        .debugRouteLoaded(route.screen)
        // Fixtures are where animations get measured, so the hitch probe (-SongbirdDebugHitches) runs here too.
        .onAppear {
            DebugHitchProbe.startIfRequested()
            DebugFrameRecorder.startIfRequested(fixturePosition: TimeInterval(route.query) ?? 96)
        }
        .task {
            if route.name == "fixture-translate" {
                UserDefaults.standard.set(true, forKey: "lyricsShowsTranslations")
            }
            guard UITestRouteSession.shared.begin() != nil else { return }
            UITestRouteSession.shared.applied()
        }
    }
}
#endif
