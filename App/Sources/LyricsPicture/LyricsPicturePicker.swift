import CoreTransferable
import DesignSystem
import LyricsKit
import Player
import SongbirdModels
import SwiftUI

/// The song's lines to pick from, and the picture they make, which is drawn again with every pick.
struct LyricsPicturePicker: View {
    let song: PlayableTrack
    let lyrics: Lyrics
    let lines: [LyricsPictureLine]
    let close: @MainActor () -> Void

    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.allstarrSheetPalette) private var palette
    @State private var pick: LyricsPicturePick
    @State private var isFull = false
    @State private var picks = 0
    @State private var refusals = 0
    @State private var art: Art?
    @State private var drawn: DrawnLyricsPicture?
    /// Starts as the player shows them and changes only the picture.
    @State private var showsTranslations = UserDefaults.standard.bool(forKey: "lyricsShowsTranslations")
    @State private var translationsAreAvailable = false
    @State private var translations: [Int: String] = [:]
    @State private var translationPhase = LyricsTranslationPhase.idle
    @State private var translationToggles = 0
    @State private var translationFailures = 0
    #if DEBUG
    @Environment(\.lyricsUsesFakeTranslations) private var usesFakeTranslations
    #endif

    private struct Art: Sendable {
        let id = UUID()
        let cover: CGImage?
        let ground: CGImage
    }

    private struct Drawing: Equatable {
        let lines: [LyricsPictureLine]
        let art: UUID?
    }

    init(
        song: PlayableTrack, lyrics: Lyrics, lines: [LyricsPictureLine], startLine: Int,
        close: @escaping @MainActor () -> Void
    ) {
        self.song = song
        self.lyrics = lyrics
        self.lines = lines
        self.close = close
        _pick = State(initialValue: LyricsPicturePick(startLine))
    }

    private var title: String { MediaTitleFormatting.song(song.title) }
    private var artist: String { MediaTitleFormatting.artist(song.artist) }

    var body: some View {
        VStack(spacing: 0) {
            LyricsPictureHeader(
                note: isFull
                    ? String(localized: "That's as many as fit.", comment: "Lyrics picture: a further line was tapped.")
                    : String(localized: "Pick up to \(LyricsPicturePick.limit) lines in a row."),
                close: close)
            GeometryReader { geometry in
                let size = geometry.size
                if dynamicTypeSize.isAccessibilitySize, size.width <= size.height {
                    // Lines this large need the whole height, so the picture scrolls away with them.
                    VStack(spacing: 0) {
                        lineList { preview.frame(height: size.height * 0.4).padding(.bottom, 16) }
                        buttons
                    }
                } else if size.width > size.height || size.width >= 600 {
                    HStack(alignment: .top, spacing: 20) {
                        preview.frame(maxWidth: min(size.width * 0.45, size.height * 0.8))
                        VStack(spacing: 0) {
                            lineList { EmptyView() }
                            buttons
                        }
                    }
                    .padding(.horizontal, 18)
                } else {
                    VStack(spacing: 0) {
                        preview.frame(height: size.height * 0.46).padding(.bottom, 8)
                        lineList { EmptyView() }
                        buttons
                    }
                }
            }
        }
        .background { translationHost }
        .sensoryFeedback(.selection, trigger: picks)
        .sensoryFeedback(.warning, trigger: refusals)
        .sensoryFeedback(.selection, trigger: translationToggles)
        .sensoryFeedback(.error, trigger: translationFailures)
        .task(id: song.artworkURL) { await loadArt() }
        .task(id: Drawing(lines: pickedLines, art: art?.id)) { await draw() }
    }

    // MARK: Picture

    private var shownLines: [LyricsPictureLine] {
        showsTranslations ? lines.map { $0.translated(by: translations) } : lines
    }

    private var pickedLines: [LyricsPictureLine] { picture(of: pick.range).lines }

    private func picture(of range: ClosedRange<Int>) -> LyricsPicture {
        LyricsPicture(
            title: title, artist: artist, lines: Array(shownLines[range]),
            hasCover: art.map { $0.cover != nil } ?? (song.artworkURL != nil))
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: SongbirdRadius.card).fill(.white.opacity(0.08))
            ZStack {
                if let drawn {
                    Image(decorative: drawn.image, scale: 1)
                        .resizable()
                        .id(drawn.id)
                        .transition(.opacity)
                        // The two pictures add up to a whole one all through the fade, so the cover doesn't dip.
                        .blendMode(.plusLighter)
                }
            }
            .compositingGroup()
            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: drawn?.id)
        }
        .aspectRatio(LyricsPicture.size, contentMode: .fit)
        .clipShape(.rect(cornerRadius: SongbirdRadius.card))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel("The picture")
        .accessibilityValue(pickedLines.flatMap(\.parts).map(\.text).joined(separator: "\n"))
    }

    private func loadArt() async {
        var cover: CGImage?
        var colors = ArtworkPalette.nowPlayingFallback
        if let url = song.artworkURL {
            cover = try? await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: 600)
            colors = await ArtworkPalette.load(from: url)?.nowPlaying ?? colors
        }
        guard !Task.isCancelled else { return }
        art = await Task.detached(priority: .userInitiated) { [cover, colors] in
            LyricsPictureGround.image(cover: cover, palette: colors, size: LyricsPicture.size)
                .map { Art(cover: cover, ground: $0) }
        }.value
        // Without a cover there is more room, with one less.
        pick.shrink { picture(of: $0).fits }
    }

    private func draw() async {
        guard let art else { return }
        let picture = picture(of: pick.range)
        let image = await Task.detached(priority: .userInitiated) {
            picture.image(cover: art.cover, ground: art.ground)
        }.value
        guard let image, !Task.isCancelled else { return }
        drawn = DrawnLyricsPicture(image: image, name: "\(title) – \(artist)")
    }

    // MARK: Lines

    private func lineList(@ViewBuilder above: () -> some View) -> some View {
        let shown = shownLines
        let above = above()
        return ScrollViewReader { proxy in
            ScrollView {
                above
                LazyVStack(spacing: 0) {
                    ForEach(shown.indices, id: \.self) { position in
                        LyricsPictureRow(
                            line: shown[position], isPicked: pick.contains(position),
                            continuesPick: pick.contains(position) && pick.contains(position - 1),
                            endsPick: pick.range.upperBound == position
                        ) {
                            tap(position)
                        }
                    }
                }
                .padding(.vertical, Self.fade)
            }
            .scrollIndicators(.hidden)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.fade)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.fade)
                }
            }
            .onAppear { proxy.scrollTo(pick.range.lowerBound, anchor: .center) }
        }
    }

    private static let fade: CGFloat = 14

    private func tap(_ position: Int) {
        var changed = pick
        let isDone = changed.tap(position) { picture(of: $0).fits }
        isFull = !isDone
        guard isDone else {
            refusals += 1
            AccessibilityNotification.Announcement(String(localized: "That's as many as fit.")).post()
            return
        }
        guard changed != pick else { return }
        picks += 1
        withAnimation(reduceMotion ? nil : SongbirdMotion.quick) { pick = changed }
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack(spacing: 12) {
            if translationsAreAvailable || translationPhase == .translating {
                LyricsFollowTranslationPill(
                    showsFollowButton: false, currentLineIsAbove: false, showsTranslationButton: true,
                    isOn: showsTranslations, phase: translationPhase, toggleFeedback: translationToggles,
                    failureFeedback: translationFailures, foreground: palette.primaryText, onFollow: {},
                    onToggle: toggleTranslations)
            }
            shareButton
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: translationsAreAvailable)
    }

    @ViewBuilder
    private var shareButton: some View {
        if let drawn {
            ShareLink(
                item: drawn, preview: SharePreview(drawn.name, image: Image(decorative: drawn.image, scale: 1))
            ) {
                shareLabel
            }
            .modifier(ShareButtonLook(palette: palette))
        } else {
            Button {
            } label: {
                shareLabel
            }
            .modifier(ShareButtonLook(palette: palette))
            .disabled(true)
        }
    }

    private var shareLabel: some View {
        Label("Share", systemImage: "square.and.arrow.up")
            .font(.headline)
            .frame(minHeight: 44)
            .padButtonWidth()
    }

    // MARK: Translations

    private var translationHost: some View {
        var usesFakeTranslator = false
        #if DEBUG
        usesFakeTranslator = usesFakeTranslations
        #endif
        return LyricsTranslationHost(
            lyrics: lyrics, songID: song.id, accountID: player?.accountId, isEnabled: true,
            showsTranslations: showsTranslations, usesFakeTranslator: usesFakeTranslator,
            onAvailabilityChange: { translationsAreAvailable = $0 },
            onTranslationsChange: { translated in
                translations = translated
                shrinkToFit()
            },
            onPhaseChange: { phase in
                translationPhase = phase
                guard phase == .failed, showsTranslations else { return }
                showsTranslations = false
                if translationToggles > 0 { translationFailures += 1 }
            })
    }

    private func toggleTranslations() {
        translationToggles += 1
        showsTranslations.toggle()
        shrinkToFit()
    }

    /// A line with its translation takes up to twice the room.
    private func shrinkToFit() {
        pick.shrink { picture(of: $0).fits }
    }
}

private struct ShareButtonLook: ViewModifier {
    let palette: ArtworkPalette

    func body(content: Content) -> some View {
        content
            .buttonStyle(.glassProminent)
            .tint(palette.primaryText)
            .foregroundStyle(palette.background)
    }
}

/// A line to pick, on one ground with the picked ones beside it.
private struct LyricsPictureRow: View {
    let line: LyricsPictureLine
    let isPicked: Bool
    let continuesPick: Bool
    let endsPick: Bool
    let tap: @MainActor () -> Void
    @Environment(\.layoutDirection) private var layoutDirection

    private var isTrailing: Bool { line.readsRightToLeft != (layoutDirection == .rightToLeft) }

    var body: some View {
        Button(action: tap) {
            VStack(alignment: isTrailing ? .trailing : .leading, spacing: 3) {
                ForEach(line.parts, id: \.index) { part in
                    let isLead = part.index == line.id
                    Text(part.text)
                        .font(isLead ? .title3.weight(.heavy) : .subheadline.weight(.bold))
                    if let translation = part.translation {
                        Text(translation)
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.secondaryText)
                    }
                }
            }
            .multilineTextAlignment(isTrailing ? .trailing : .leading)
            .foregroundStyle(isPicked ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondaryText))
            .padding(.vertical, 9)
            .padding(.top, line.startsStanza ? 12 : 0)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: isTrailing ? .trailing : .leading)
            .background {
                if isPicked {
                    UnevenRoundedRectangle(
                        topLeadingRadius: continuesPick ? 0 : SongbirdRadius.control,
                        bottomLeadingRadius: endsPick ? SongbirdRadius.control : 0,
                        bottomTrailingRadius: endsPick ? SongbirdRadius.control : 0,
                        topTrailingRadius: continuesPick ? 0 : SongbirdRadius.control
                    )
                    .fill(.white.opacity(0.14))
                    // The space before a new stanza belongs to the pick only inside of it.
                    .padding(.top, line.startsStanza && !continuesPick ? 12 : 0)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .accessibilityLabel(line.parts.map(\.text).joined(separator: "\n"))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// What the share sheet hands on: the picture alone, under the song's name.
struct DrawnLyricsPicture: Identifiable, Transferable {
    let id = UUID()
    let image: CGImage
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { picture in
            guard let data = LyricsPicture.png(of: picture.image) else { throw CocoaError(.fileWriteUnknown) }
            return data
        }
        .suggestedFileName { $0.name.replacing("/", with: "-") + ".png" }
    }
}
