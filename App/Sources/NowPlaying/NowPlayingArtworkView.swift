import DesignSystem
import LyricsKit
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The cover and its reverse-side liner notes.
struct NowPlayingArtworkView: View {
    let track: PlayableTrack
    let detail: SongDetail?
    let lyrics: Lyrics?
    let isLoading: Bool
    let palette: ArtworkPalette?
    @Binding var showsNotes: Bool
    var side: CGFloat = 320
    var isTabletLayout = false
    var isCompact = false
    var cornerRadius: CGFloat? = nil
    var flipAnimation: Animation = .spring(duration: 0.5, bounce: 0.12)
    var onActivate: (@MainActor () -> Void)? = nil
    /// A sideways swipe slides the cover off the neighbouring song's, like a photograph off a pile.
    var allowsSongSwipe = false

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingArtworkView")
        cover(side: side)
            .padding(.top, 9)
            .frame(maxWidth: .infinity)
    }

    func cover(side: CGFloat) -> some View {
        NowPlayingArtworkCover(
            track: track, detail: detail, lyrics: lyrics, isLoading: isLoading,
            palette: palette, showsNotes: showsNotes, side: side,
            isTabletLayout: isTabletLayout, isCompact: isCompact,
            cornerRadius: cornerRadius, flipAnimation: flipAnimation, onFlip: flip,
            allowsSongSwipe: allowsSongSwipe
        )
    }

    var linerNotes: some View {
        LinerNotesContent(
            track: track, detail: detail, lyrics: lyrics, isLoading: isLoading,
            color: palette?.primaryText ?? .white,
            background: palette?.background ?? ArtworkPalette.nowPlayingFallback.background
        )
    }

    private func flip() {
        if let onActivate {
            onActivate()
        } else {
            showsNotes.toggle()
        }
    }
}

private struct NowPlayingArtworkCover: View {
    let track: PlayableTrack
    let detail: SongDetail?
    let lyrics: Lyrics?
    let isLoading: Bool
    let palette: ArtworkPalette?
    let showsNotes: Bool
    let side: CGFloat
    let isTabletLayout: Bool
    let isCompact: Bool
    let cornerRadius: CGFloat?
    let flipAnimation: Animation
    let onFlip: @MainActor () -> Void
    var allowsSongSwipe = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The flip's own angle, animated from here. Following `showsNotes` with an implicit animation lost the flip
    /// whenever the change arrived together with a mode switch that disables animations: the notes showed mirrored
    /// in the cover's place, and the turn back to the cover was a cut. Nil until the first flip.
    @State private var flipAngle: Double?

    var body: some View {
        let angle = flipAngle ?? (showsNotes ? 180.0 : 0)
        ZStack(alignment: .top) {
            NowPlayingSongArtwork(
                track: track, side: side,
                cornerRadius: cornerRadius
                    ?? (isTabletLayout ? SongbirdRadius.coverHeroLarge : SongbirdRadius.coverHero),
                isEnabled: !showsNotes, followsSwipe: allowsSongSwipe && !showsNotes
            )
            // One modifier turns a face and decides whether it shows, so the two can't come apart.
            .modifier(SongArtworkFace(angle: angle, front: true, crossfade: reduceMotion))
            .accessibilityHidden(showsNotes)
            notes(side: side)
                .modifier(SongArtworkFace(angle: angle, front: false, crossfade: reduceMotion))
                .allowsHitTesting(showsNotes && !isCompact)
                .accessibilityHidden(!showsNotes)
        }
        .frame(width: side)
        .shadow(
            color: .black.opacity(isTabletLayout ? 0.5 : 0.35), radius: isTabletLayout ? 30 : 27,
            y: isTabletLayout ? 30 : 26
        )
        .contentShape(.rect(cornerRadius: isTabletLayout ? SongbirdRadius.coverHeroLarge : SongbirdRadius.coverHero))
        .onTapGesture { onFlip() }
        // The big cover goes with the finger; the small one beside the title shares the title's swipe.
        .modifier(
            NowPlayingSongSwipeGesture(
                travel: isCompact ? NowPlayingSongSwipe.titleTravel : side * NowPlayingSwipeCover.travel,
                isEnabled: allowsSongSwipe && !showsNotes
            )
        )
        .accessibilityElement(children: showsNotes ? .contain : .ignore)
        .accessibilityLabel(
            isCompact
                ? String(localized: "Show cover")
                : (showsNotes
                    ? String(localized: "Liner notes")
                    : String(localized: "\(MediaTitleFormatting.album(track.album ?? track.title)) artwork"))
        )
        .accessibilityHint(
            isCompact || showsNotes
                ? String(localized: "Shows the cover")
                : String(localized: "Shows liner notes")
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onFlip() }
        .hoverEffect(.highlight)
        // Latched once it is on screen: left following `showsNotes`, the very first flip was drawn at its end before
        // the animation below could start.
        .onAppear { if flipAngle == nil { flipAngle = showsNotes ? 180 : 0 } }
        .onChange(of: showsNotes) { _, shows in
            withAnimation(reduceMotion ? NowPlayingTransition.fade : flipAnimation) { flipAngle = shows ? 180 : 0 }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: showsNotes)
    }

    private func notes(side: CGFloat) -> some View {
        notesContent(side: side)
            .background(
                (palette?.background ?? ArtworkPalette.nowPlayingFallback.background).shadow(
                    .inner(color: .black.opacity(0.2), radius: 30)),
                in: .rect(cornerRadius: isTabletLayout ? SongbirdRadius.coverHeroLarge : SongbirdRadius.coverHero)
            )
            .overlay {
                RoundedRectangle(
                    cornerRadius: isTabletLayout ? SongbirdRadius.coverHeroLarge : SongbirdRadius.coverHero
                )
                .strokeBorder((palette?.primaryText ?? .white).opacity(0.12), lineWidth: 1)
            }
            .clipShape(.rect(cornerRadius: isTabletLayout ? SongbirdRadius.coverHeroLarge : SongbirdRadius.coverHero))
    }

    private func notesContent(side: CGFloat) -> some View {
        LinerNotesContent(
            track: track, detail: detail, lyrics: lyrics, isLoading: isLoading,
            color: palette?.primaryText ?? .white,
            background: palette?.background ?? ArtworkPalette.nowPlayingFallback.background,
            includesFlipHint: true
        )
        .frame(width: side, height: side)
    }
}

struct NowPlayingSongArtwork: View {
    let track: PlayableTrack
    let side: CGFloat
    let cornerRadius: CGFloat
    var isEnabled = true
    /// Whether a sideways swipe slides this cover off the neighbouring song's.
    var followsSwipe = false
    /// Darkens the lower part for the buttons on top. It belongs to each picture, so it turns and slides with it.
    var scrim: NowPlayingCoverScrim? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(NowPlayingSongSwipe.self) private var swipe: NowPlayingSongSwipe?
    @Environment(\.displayScale) private var displayScale
    @State private var frontTrack: PlayableTrack?
    @State private var backTrack: PlayableTrack?
    @State private var showsFront = true
    @State private var angle = 0.0
    @State private var transitionID: UUID?
    @State private var probe = CoverTurnProbe()
    /// The neighbours `hold` was last given, as the queue named them.
    @State private var heldTracks: [PlayableTrack] = []

    var body: some View {
        let progress = followsSwipe ? swipe?.progress ?? 0 : 0
        let shownStep = followsSwipe ? swipe?.neighbour?.step : nil
        ZStack {
            // The neighbouring songs' covers lie under this one, already loaded: the one a swipe is heading for
            // shows through as the top cover slides off it, and comes up to full size as it takes its place.
            if followsSwipe, let queue = player?.queue {
                ForEach([-1, 1], id: \.self) { step in
                    if let under = NowPlayingSongSwipe.neighbour(step: step, in: queue) {
                        ArtworkImage(url: under.artworkURL, item: under.coverItem, cornerRadius: cornerRadius)
                            .overlay { scrim?.gradient(cornerRadius: cornerRadius) }
                            .overlay {
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .fill(.black.opacity(NowPlayingSwipeCover.underShade(progress)))
                            }
                            .scaleEffect(NowPlayingSwipeCover.underScale(progress))
                            .opacity(shownStep == step ? 1 : 0)
                    }
                }
            }
            ZStack {
                ArtworkImage(
                    url: (frontTrack ?? track).artworkURL, item: (frontTrack ?? track).coverItem,
                    cornerRadius: cornerRadius
                )
                .overlay { scrim?.gradient(cornerRadius: cornerRadius) }
                .modifier(SongArtworkFace(angle: angle, front: true, crossfade: reduceMotion, probe: probe))
                ArtworkImage(
                    url: (backTrack ?? track).artworkURL, item: (backTrack ?? track).coverItem,
                    cornerRadius: cornerRadius
                )
                .overlay { scrim?.gradient(cornerRadius: cornerRadius) }
                .modifier(SongArtworkFace(angle: angle, front: false, crossfade: reduceMotion))
            }
            .opacity(NowPlayingSwipeCover.topOpacity(progress))
            .offset(x: progress * side * NowPlayingSwipeCover.travel)
            .rotationEffect(NowPlayingSwipeCover.angle(progress), anchor: .bottom)
        }
        .frame(width: side, height: side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: track, initial: true) { oldTrack, newTrack in
            update(from: oldTrack, to: newTrack)
        }
        .onChange(of: isEnabled) {
            if !isEnabled { reset() }
        }
        .onChange(of: reduceMotion) { reset() }
        // The songs either side stay decoded, so the face a skip turns in shows its picture from the start
        // (`ArtworkPipeline.hold`). Only the big cover: the small one beside the title needs a smaller size.
        .task(id: heldCovers) {
            guard side >= Self.holdsFrom else { return }
            heldTracks = heldCovers
            ArtworkPipeline.shared.hold(
                heldCovers.map { (url: $0.artworkURL, item: $0.coverItem) }, size: CGSize(width: side, height: side),
                scale: displayScale)
        }
        .onDisappear {
            guard side >= Self.holdsFrom else { return }
            ArtworkPipeline.shared.hold([], size: .zero, scale: displayScale)
        }
    }

    private static let holdsFrom: CGFloat = 200

    private var heldCovers: [PlayableTrack] {
        guard let queue = player?.queue else { return [] }
        return [-1, 1].compactMap { NowPlayingSongSwipe.neighbour(step: $0, in: queue) }
    }

    private func update(from oldTrack: PlayableTrack, to newTrack: PlayableTrack) {
        // A song a swipe brought in was under the old cover a moment ago: it takes the top place as it is.
        guard isEnabled, frontTrack != nil, !(followsSwipe && swipe?.arrivedTrackID == newTrack.id) else {
            #if DEBUG
            ArtworkCoverDebug.note(
                "reset to \(newTrack.title) (enabled \(isEnabled), swiped \(swipe?.arrivedTrackID == newTrack.id))")
            #endif
            reset()
            return
        }
        #if DEBUG
        ArtworkCoverDebug.note(
            "\(oldTrack.id == newTrack.id ? "same song" : "new song") \(newTrack.title), turning \(transitionID != nil), "
                + "cover \(newTrack.artworkURL?.lastPathComponent ?? "none")")
        #endif
        // During a turn, a newer song takes the face coming round while that face is still out of view; once it
        // shows, the newer song needs another half turn.
        let isComingRoundInView = probe.shows(restAngle: showsFront ? 0 : 180)
        if oldTrack.id != newTrack.id, transitionID == nil || isComingRoundInView {
            showsFront.toggle()
            // The queue and the song's own details can name one cover by two addresses (the music server's and
            // the server in front of it): the face turns in with the address that was held, and the song's own
            // takes over without a blank in between (`ArtworkImage` keeps the same cover while it loads).
            let incoming = (heldTracks + heldCovers).first { $0.id == newTrack.id } ?? newTrack
            setIncoming(incoming)
            #if DEBUG
            let face = ArtworkPipeline.shared.currentCover(incoming.artworkURL, item: incoming.coverItem)
            ArtworkCoverDebug.note(
                "face \(face?.absoluteString.suffix(70) ?? "none"), held \(heldTracks.map(\.title)), "
                    + "next \(heldCovers.map(\.title))")
            #endif
            let id = UUID()
            transitionID = id
            let isPrevious =
                player?.queue.history.last?.track.id != oldTrack.id
                && player?.queue.peekNext()?.id == oldTrack.id
            #if DEBUG
            ArtworkCoverDebug.note("turn \(isPrevious ? "backwards" : "forwards") to \(newTrack.title)")
            #endif
            withAnimation(
                reduceMotion ? SongbirdMotion.quick : .spring(SongArtworkFace.turn),
                completionCriteria: .removed
            ) {
                angle += isPrevious ? -180 : 180
            } completion: {
                guard transitionID == id else { return }
                transitionID = nil
            }
        } else {
            // Newer details for the same song, or a skip while the face coming round is out of view: only that
            // face changes.
            setIncoming(newTrack)
        }
    }

    private func setIncoming(_ track: PlayableTrack) {
        if showsFront { frontTrack = track } else { backTrack = track }
    }

    private func reset() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            transitionID = nil
            frontTrack = track
            backTrack = track
            showsFront = true
            angle = 0
        }
    }
}

struct NowPlayingCoverScrim: Equatable {
    let color: Color
    let opacity: Double

    func gradient(cornerRadius: CGFloat) -> some View {
        LinearGradient(
            stops: [
                .init(color: color.opacity(0), location: 0.36), .init(color: color.opacity(0.55), location: 0.62),
                .init(color: color.opacity(0.88), location: 0.86), .init(color: color.opacity(0.9), location: 1),
            ], startPoint: .top, endPoint: .bottom
        )
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        .opacity(opacity)
        .allowsHitTesting(false)
    }
}

extension SongArtworkFace {
    /// The half turn a cover makes for each song change.
    static let turn = Spring(duration: 0.55, bounce: 0.1)
}

/// The angle a turning cover is drawn at, as its face last drew it: what is on screen, which a clock can't tell
/// when a busy moment holds the turn back. Written while drawing, so reading it changes nothing on screen.
@MainActor
final class CoverTurnProbe {
    var angle = 0.0

    /// Whether the face shown at rest at `restAngle` (0 for the front, 180 for the back) is turned towards the
    /// viewer now.
    func shows(restAngle: Double) -> Bool {
        cos((angle - restAngle) * .pi / 180) > 0
    }
}

struct SongArtworkFace: AnimatableModifier, Sendable {
    var angle: Double
    let front: Bool
    let crossfade: Bool
    var probe: CoverTurnProbe?
    /// How much larger the near edge gets on its way round.
    var perspective: CGFloat = 0.6

    nonisolated var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let _ = probe.map { $0.angle = angle }
        let faceAngle = angle - (front ? 0 : 180)
        let facing = cos(faceAngle * .pi / 180)
        content
            .rotation3DEffect(.degrees(crossfade ? 0 : faceAngle), axis: (x: 0, y: 1, z: 0), perspective: perspective)
            .opacity(crossfade ? min(1, max(0, (facing + 1) / 2)) : (facing > 0 ? 1 : 0))
    }
}

struct LinerNotesContent: View {
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    let track: PlayableTrack
    let detail: SongDetail?
    let lyrics: Lyrics?
    let isLoading: Bool
    let color: Color
    var background: Color = ArtworkPalette.nowPlayingFallback.background
    var includesFlipHint = false
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var headingSize: CGFloat = 10
    @State private var actionsHeight: CGFloat = 0
    @State private var bottomFadeHeight: CGFloat = 0

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        rows
                        fixActions
                        flipHint
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
            } else {
                standardContent
            }
        }
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var standardContent: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                rows
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, actionsHeight + 10)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(24, max(0, geometry.contentSize.height - geometry.visibleRect.maxY))
            } action: { _, value in
                bottomFadeHeight = value
            }
            .mask {
                GeometryReader { geometry in
                    let height = max(1, geometry.size.height)
                    let end = max(0, (height - actionsHeight - 10) / height)
                    let start = max(0, end - bottomFadeHeight / height)
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0),
                            .init(color: .white, location: start),
                            .init(color: bottomFadeHeight > 0 ? .clear : .white, location: end),
                            .init(color: bottomFadeHeight > 0 ? .clear : .white, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                }
            }
            VStack(spacing: 8) {
                fixActions
                flipHint
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                actionsHeight = $0
            }
        }
    }

    private var fixActions: some View {
        AllstarrFixActions(track: track, presentation: .linerNotes, color: color, background: background)
    }

    @ViewBuilder
    private var flipHint: some View {
        if includesFlipHint {
            Text("Tap the notes to flip back to the cover")
                .font(.caption)
                .foregroundStyle(color.opacity(0.6))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading
                    Spacer(minLength: 8)
                    sideLabel
                }
                VStack(alignment: .leading, spacing: 4) {
                    heading
                    sideLabel
                }
            }
            Rectangle()
                .fill(color.opacity(0.14))
                .frame(height: 1)
            if let detail {
                sleeveFacts(detail)
            } else if isLoading {
                LoadingDots(color: color)
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .accessibilityLabel("Loading liner notes")
            } else {
                Text("Song details are unavailable")
                    .font(.caption)
                    .foregroundStyle(color.opacity(0.65))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var heading: some View {
        Text("LINER NOTES")
            .font(.system(size: headingSize, weight: .heavy))
            .tracking(1.6)
            .foregroundStyle(color.opacity(0.55))
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var sideLabel: some View {
        if let number = track.trackNumber {
            Text("SIDE \(sideName) · \(number.formatted(.number.precision(.integerLength(2)).grouping(.never)))")
                .font(.system(size: headingSize, weight: .bold))
                .tracking(1)
                .foregroundStyle(color.opacity(0.45))
        }
    }

    private var sideName: String {
        let disc = track.discNumber ?? 1
        return (1...26).contains(disc) ? String(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")[disc - 1]) : disc.formatted()
    }

    private func sleeveFacts(_ detail: SongDetail) -> some View {
        let facts = LinerNotesFacts(
            detail: detail.withAllstarrListening(factsStore), track: track, now: .now, calendar: calendar,
            locale: locale, lyrics: lyrics, awaitsPlays: factsStore?.awaitsPlays(of: detail.song.id) == true)
        let columns = Array(
            repeating: GridItem(.flexible(minimum: 0), spacing: 10, alignment: .topLeading),
            count: dynamicTypeSize.isAccessibilitySize ? 1 : 3
        )
        return VStack(alignment: .leading, spacing: 10) {
            if facts.album != nil || facts.sleeveLine != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let album = facts.album {
                        Text(album)
                            .font(.headline.weight(.heavy))
                            .tracking(-0.2)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if let sleeveLine = facts.sleeveLine {
                        Text(sleeveLine)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(color.opacity(0.65))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(facts.items) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label)
                            .textCase(.uppercase)
                            .font(.system(size: headingSize, weight: .black))
                            .tracking(1.2)
                            .foregroundStyle(color.opacity(0.45))
                        Text(item.value)
                            .font(.caption.weight(.bold))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(item.label), \(item.value)")
                }
            }
            if !facts.credits.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(facts.credits.enumerated()), id: \.offset) { _, credit in
                        Text(
                            "\(Text(credit.role).fontWeight(.semibold).foregroundStyle(color.opacity(0.55))) \(Text(credit.names).foregroundStyle(color.opacity(0.9)))"
                        )
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// The title, artist and song actions above lyrics or below the cover.
struct NowPlayingTrackHeader<MenuItems: View>: View {
    let track: PlayableTrack
    let detail: SongDetail?
    let compact: Bool
    let isFavorite: Bool
    let favoriteIsUpdating: Bool
    let palette: ArtworkPalette?
    let onFavorite: @MainActor () -> Void
    var isTabletLayout = false
    var includesArtwork = true
    var onArtwork: @MainActor () -> Void = {}
    var artworkSide: CGFloat = NowPlayingCoverGeometry.compactSide
    var usesStaticArtwork = false
    var onArtist: (@MainActor () -> Void)? = nil
    var onAlbum: (@MainActor () -> Void)? = nil
    var onSource: (@MainActor () -> Void)? = nil
    var artistLinks: [NowPlayingArtistLink] = []
    var sourceTitle: String? = nil
    @ViewBuilder var menuItems: @MainActor () -> MenuItems
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @ScaledMetric(relativeTo: .body) private var compactTitleSize: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var compactArtistSize: CGFloat = 15
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var artistSize: CGFloat = 19
    @ScaledMetric(relativeTo: .title) private var tabletTitleSize: CGFloat = 26
    @ScaledMetric(relativeTo: .title3) private var tabletArtistSize: CGFloat = 20

    private var color: Color { palette?.primaryText ?? .white }
    private var facts: ItemFacts? { factsStore?.facts(for: track.id) }
    private var keep: ItemFacts.Keep? { facts?.isExternal == true ? facts?.keep : nil }

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingTrackHeader")
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: compact ? 12 : 10))
        layout {
            if compact, includesArtwork {
                Button(action: onArtwork) {
                    Group {
                        if usesStaticArtwork {
                            ArtworkImage(
                                url: track.artworkURL, item: track.coverItem, cornerRadius: SongbirdRadius.coverRow)
                        } else {
                            NowPlayingSongArtwork(
                                track: track, side: artworkSide, cornerRadius: SongbirdRadius.coverRow)
                        }
                    }
                    .frame(width: artworkSide, height: artworkSide)
                    .shadow(color: .black.opacity(0.3), radius: 7, y: 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show cover")
            }
            NowPlayingSwipeTitles { neighbour in titles(neighbour) }
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 2) {
                Button(action: onFavorite) {
                    SongSaveGlyph(
                        isSaved: isFavorite,
                        keep: keep,
                        size: 22,
                        weight: .semibold,
                        controlSize: 44,
                        badgeBackground: .white,
                        badgeForeground: palette?.background ?? ArtworkPalette.nowPlayingFallback.background
                    )
                }
                .buttonStyle(NowPlayingGlyphButtonStyle())
                .accessibilityLabel(
                    keep?.state == .kept || keep?.state == .inProgress
                        ? SongSaveGlyph.label(isSaved: isFavorite, keep: keep)
                        : (isFavorite ? String(localized: "Unfavorite") : String(localized: "Favorite"))
                )
                .accessibilityHint(isFavorite && keep != nil ? String(localized: "Removes it from your favorites") : "")
                .disabled(favoriteIsUpdating)
                .hoverEffect(.highlight)
                Menu {
                    menuItems()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 22, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .menuStyle(.button)
                .buttonStyle(NowPlayingGlyphButtonStyle())
                .accessibilityLabel("More actions for \(MediaTitleFormatting.song(track.title))")
            }
        }
        .foregroundStyle(color)
    }

    private var artistLine: some View {
        NowPlayingArtistMenu(
            artist: MediaTitleFormatting.artist(track.artist), onArtist: onArtist, onAlbum: onAlbum, onSource: onSource,
            artistLinks: artistLinks, albumTitle: (detail?.albumTitle ?? track.album).map(MediaTitleFormatting.album),
            sourceTitle: sourceTitle, limitsLines: compact && !dynamicTypeSize.isAccessibilitySize
        )
    }

    /// The title and artist of the header's own song, or of the neighbour a swipe is bringing in.
    private func titles(_ neighbour: PlayableTrack?) -> some View {
        let shown = neighbour ?? track
        let isExplicit =
            factsStore?.facts(for: shown.id)?.explicit
            ?? (neighbour == nil ? detail?.song.isExplicit : nil) ?? false
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: compact ? 6 : 7) {
                Text(MediaTitleFormatting.song(shown.title))
                    .modifier(
                        NowPlayingHeaderFont(
                            size: isTabletLayout ? tabletTitleSize : (compact ? compactTitleSize : titleSize),
                            weight: compact ? .semibold : .heavy
                        )
                    )
                    .lineLimit(compact && !dynamicTypeSize.isAccessibilitySize ? 1 : nil)
                if !isTabletLayout, isExplicit {
                    ExplicitBadge()
                        .fixedSize()
                }
            }
            .accessibilityAddTraits(.isHeader)
            Group {
                if neighbour == nil {
                    artistLine
                } else {
                    NowPlayingArtistMenu(
                        artist: MediaTitleFormatting.artist(shown.artist),
                        limitsLines: compact && !dynamicTypeSize.isAccessibilitySize
                    )
                }
            }
            .modifier(
                NowPlayingHeaderFont(
                    size: isTabletLayout ? tabletArtistSize : (compact ? compactArtistSize : artistSize),
                    weight: .regular)
            )
            .lineLimit(compact && !dynamicTypeSize.isAccessibilitySize ? 1 : nil)
            .foregroundStyle(color.opacity(compact ? 0.72 : 0.75))
        }
    }
}

/// One artist of the playing song and what opens their page.
struct NowPlayingArtistLink {
    let name: String
    let action: @MainActor () -> Void
}

/// The artist's name under the title. A tap offers where to go, like Apple Music: the artist, the
/// album, and the playlist the song is playing from. The album's name no longer shares the line, where both often
/// didn't fit. Plain text when there is nowhere to go.
struct NowPlayingArtistMenu: View {
    let artist: String
    var onArtist: (@MainActor () -> Void)?
    var onAlbum: (@MainActor () -> Void)?
    var onSource: (@MainActor () -> Void)?
    /// Each artist of a song by several; empty for a song by one.
    var artistLinks: [NowPlayingArtistLink] = []
    /// The entries name where they go; without a name they say Album or Playlist.
    var albumTitle: String?
    var sourceTitle: String?
    var limitsLines = true

    var body: some View {
        if onArtist == nil, onAlbum == nil, onSource == nil, artistLinks.isEmpty {
            name
        } else {
            // Apple Music's shape: what the entry does, with where it goes named under it.
            Menu {
                if artistLinks.count > 1 {
                    ForEach(artistLinks.indices, id: \.self) { index in
                        entry(
                            String(localized: "Go to Artist"), artistLinks[index].name, "person",
                            artistLinks[index].action)
                    }
                } else if let onArtist {
                    entry(String(localized: "Go to Artist"), artist, "person", onArtist)
                }
                if let onAlbum {
                    entry(String(localized: "Go to Album"), albumTitle, "square.stack", onAlbum)
                }
                if let onSource {
                    entry(String(localized: "Go to Playlist"), sourceTitle, "music.note.list", onSource)
                }
            } label: {
                name.contentShape(NowPlayingLinkHitArea())
            }
            .menuStyle(.button)
            .buttonStyle(NowPlayingLinkButtonStyle())
            .accessibilityLabel(artist)
            .accessibilityHint("Shows where to go from this song")
        }
    }

    /// A second text in a menu row is its subtitle.
    private func entry(
        _ title: String, _ detail: String?, _ symbol: String, _ action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
            if let detail { Text(detail) }
            Image(systemName: symbol)
        }
        .accessibilityLabel(detail.map { "\(title), \($0)" } ?? title)
    }

    private var name: some View {
        Text(artist)
            .lineLimit(limitsLines ? 1 : nil)
            .contentTransition(.opacity)
    }
}

/// Text that dims while pressed, for the artist and album in the Now Playing header.
private struct NowPlayingLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.5 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(NowPlayingLinkHitArea())
    }
}

/// Expands the text's hit region without changing the header's baselines or spacing.
private struct NowPlayingLinkHitArea: Shape {
    func path(in rect: CGRect) -> Path {
        let width = max(44, rect.width)
        let height = max(44, rect.height)
        return Path(CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height))
    }
}

/// Shared press feedback for the bare Now Playing actions and mode buttons.
struct NowPlayingGlyphButtonStyle: ButtonStyle {
    var isSelected = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .background(.white.opacity(isSelected || configuration.isPressed ? 0.2 : 0), in: .circle)
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(
                configuration.isPressed
                    ? .easeOut(duration: 0.08)
                    : (reduceMotion ? SongbirdMotion.quickOut : .spring(response: 0.3, dampingFraction: 0.62)),
                value: configuration.isPressed
            )
    }
}

private struct NowPlayingHeaderFont: AnimatableModifier, Sendable {
    var size: CGFloat
    let weight: Font.Weight

    nonisolated var animatableData: CGFloat {
        get { size }
        set { size = newValue }
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}

/// Moves one cover between two fixed sets of song information and actions.
struct NowPlayingHeaderLayout: Layout, Sendable {
    var compactProgress: CGFloat
    var coverProgress: CGFloat
    let coverSide: CGFloat
    var isPhoneLandscape = false
    var landscapeStageHeight: CGFloat = 0
    var landscapeColumnLeading: CGFloat = 0
    var landscapeHiddenProgress: CGFloat = 0
    /// The portrait stage height. Artwork view centers the expanded block in it; the inset is computed from the
    /// final expanded height, so the title and artist never drift while the cover grows or shrinks.
    var stageHeight: CGFloat = 0

    nonisolated var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(compactProgress, coverProgress), landscapeHiddenProgress) }
        set {
            compactProgress = newValue.first.first
            coverProgress = newValue.first.second
            landscapeHiddenProgress = newValue.second
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? coverSide + 60
        let frames = frames(width: width, subviews: subviews)
        return CGSize(width: width, height: frames.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(width: bounds.width, subviews: subviews)
        subviews[0].place(
            at: CGPoint(x: bounds.minX + frames.cover.x, y: bounds.minY + frames.cover.y),
            anchor: .topLeading, proposal: ProposedViewSize(width: coverSide, height: coverSide)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + frames.compactHeader.minX, y: bounds.minY + frames.compactHeader.minY),
            anchor: .topLeading, proposal: ProposedViewSize(frames.compactHeader.size)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.minX + frames.expandedHeader.minX, y: bounds.minY + frames.expandedHeader.minY),
            anchor: .topLeading, proposal: ProposedViewSize(frames.expandedHeader.size)
        )
    }

    private func frames(
        width: CGFloat, subviews: Subviews
    ) -> (cover: CGPoint, compactHeader: CGRect, expandedHeader: CGRect, height: CGFloat) {
        if isPhoneLandscape {
            let expandedWidth = max(1, width - landscapeColumnLeading)
            let expandedSize = subviews[2].sizeThatFits(ProposedViewSize(width: expandedWidth, height: nil))
            let compactWidth = max(1, width)
            let compactSize = subviews[1].sizeThatFits(ProposedViewSize(width: compactWidth, height: nil))
            return (
                CGPoint(
                    x: -(coverSide + 48) * landscapeHiddenProgress, y: max(0, (landscapeStageHeight - coverSide) / 2)),
                CGRect(x: 0, y: max(0, (52 - compactSize.height) / 2), width: compactWidth, height: compactSize.height),
                CGRect(x: landscapeColumnLeading, y: 0, width: expandedWidth, height: expandedSize.height),
                landscapeStageHeight
            )
        }
        let progress = min(1, max(0, compactProgress))
        let coverProgress = min(1, max(0, self.coverProgress))
        let compactWidth = max(0, width - NowPlayingCoverGeometry.compactHeaderLeading - 24)
        let compactSize = subviews[1].sizeThatFits(ProposedViewSize(width: compactWidth, height: nil))
        let compactHeight = max(NowPlayingCoverGeometry.compactSide, compactSize.height)
        let expandedWidth = max(0, width - 56)
        let expandedSize = subviews[2].sizeThatFits(ProposedViewSize(width: expandedWidth, height: nil))
        let expandedHeight = 34 + coverSide + 26 + expandedSize.height
        // Matches the 30 pt the stage adds below the expanded header.
        let centeringInset = max(0, (stageHeight - expandedHeight - 30) / 2)
        let inset = centeringInset * (1 - coverProgress)
        let coverY = inset + 34 + ((compactHeight - NowPlayingCoverGeometry.compactSide) / 2 - 34) * coverProgress
        let expandedHeaderY = centeringInset + 34 + coverSide + 26
        return (
            CGPoint(x: (width - coverSide) / 2 + (24 - (width - coverSide) / 2) * coverProgress, y: coverY),
            CGRect(
                x: NowPlayingCoverGeometry.compactHeaderLeading, y: (compactHeight - compactSize.height) / 2,
                width: compactWidth, height: compactSize.height
            ),
            CGRect(x: 28, y: expandedHeaderY, width: expandedWidth, height: expandedSize.height),
            centeringInset + expandedHeight + (compactHeight - centeringInset - expandedHeight) * progress
        )
    }
}

extension NowPlayingTrackHeader where MenuItems == EmptyView {
    // Existing preview fixtures supply cover callbacks; actions no longer use them.
    init(
        track: PlayableTrack, detail: SongDetail?, compact: Bool, isFavorite: Bool,
        favoriteIsUpdating: Bool, showsNotes _: Bool, palette: ArtworkPalette?,
        onFavorite: @escaping @MainActor () -> Void, onMore _: @MainActor () -> Void,
        isTabletLayout: Bool = false
    ) {
        self.init(
            track: track, detail: detail, compact: compact, isFavorite: isFavorite,
            favoriteIsUpdating: favoriteIsUpdating, palette: palette, onFavorite: onFavorite,
            isTabletLayout: isTabletLayout, menuItems: { EmptyView() }
        )
    }
}

struct NowPlayingMetadata: View {
    let track: PlayableTrack
    let detail: SongDetail?
    let albumTrackCount: Int?
    let color: Color
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NowPlayingTagLayout {
            if let album = detail?.albumTitle ?? track.album {
                // One line (two at accessibility sizes): a long album name wrapped to three lines and pushed the
                // next row of chips under the controls panel.
                chip(
                    detail?.year.map { "\(MediaTitleFormatting.album(album)) · \($0)" }
                        ?? MediaTitleFormatting.album(album),
                    lineLimit: dynamicTypeSize.isAccessibilitySize ? 2 : 1
                )
            }
            if let number = track.trackNumber {
                if let albumTrackCount, albumTrackCount >= number {
                    chip(
                        String(
                            localized:
                                "Track \(number.formatted(.number.grouping(.never))) of \(albumTrackCount.formatted(.number.grouping(.never)))"
                        ))
                } else {
                    chip(String(localized: "Track \(number.formatted(.number.grouping(.never)))"))
                }
            }
            if let plays = detail?.song.shownPlayCount(factsStore), plays > 0 {
                chip(String(localized: "Played \(plays.formatted())×"))
            }
        }
        .foregroundStyle(color)
    }

    private func chip(_ text: String, lineLimit: Int? = nil) -> some View {
        Text(text)
            .font(.caption2.bold())
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: .rect(cornerRadius: SongbirdRadius.coverRow))
            .overlay {
                RoundedRectangle(cornerRadius: SongbirdRadius.coverRow).strokeBorder(color.opacity(0.16), lineWidth: 1)
            }
    }
}

private struct NowPlayingTagLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrangement(width: bounds.width, subviews: subviews).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrangement(width proposedWidth: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let width = max(0, proposedWidth ?? .greatestFiniteMagnitude)
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = subview.sizeThatFits(ProposedViewSize(width: min(width, ideal.width), height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + 6
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + 6
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: proposedWidth ?? usedWidth, height: y + rowHeight), frames)
    }
}

#Preview("Liner notes · Song facts") {
    let track = PlayableTrack(
        id: "feels", title: "Feels", artist: "Calvin Harris",
        album: "Funk Wav Bounces Vol. 1", trackNumber: 8, duration: 223, container: "flac"
    )
    let calendar = Calendar(identifier: .gregorian)
    let detail = SongDetail(
        song: LibraryTrack(track: track, playCount: 70), albumTitle: "Funk Wav Bounces Vol. 1", year: 2017,
        quality: AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000),
        lastPlayed: calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 12)),
        credits: [
            Credit(role: "Written by", names: ["Calvin Harris", "Pharrell Williams", "Katy Perry", "Big Sean"]),
            Credit(role: "Produced by", names: ["Calvin Harris"]),
        ],
        genres: ["Funk", "Pop"], tags: [],
        releaseDate: calendar.date(from: DateComponents(year: 2017, month: 6, day: 30, hour: 12)),
        labels: ["Columbia"], trackNumber: 8, trackCount: 10, duration: 223,
        dateAdded: calendar.date(from: DateComponents(year: 2026, month: 10, day: 12, hour: 12))
    )
    LinerNotesContent(track: track, detail: detail, lyrics: nil, isLoading: false, color: .white)
        .frame(width: 320, height: 320)
        .background(ArtworkPalette.nowPlayingFallback.background, in: .rect(cornerRadius: SongbirdRadius.coverHero))
        .preferredColorScheme(.dark)
}

private struct NowPlayingCoverPreview: View {
    var isTabletLayout = false
    @State var showsNotes = false
    @State private var index = 0
    @State private var isFavorite = false

    private let palette = ArtworkPalette.nowPlayingFallback
    private let tracks = [
        PlayableTrack(
            id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren",
            album: "Paper Moons", trackNumber: 2
        ),
        PlayableTrack(
            id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes",
            album: "Paper Moons", trackNumber: 3
        ),
    ]

    var body: some View {
        let track = tracks[index]
        let detail = SongDetail(
            song: LibraryTrack(track: track, playCount: 22), albumTitle: track.album, year: 2026,
            quality: AudioQuality(codec: "flac", isLossless: true), lastPlayed: nil,
            credits: [], genres: [], tags: []
        )
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                NowPlayingArtworkView(
                    track: track, detail: detail, lyrics: nil, isLoading: false,
                    palette: palette, showsNotes: $showsNotes, isTabletLayout: isTabletLayout
                )
                .cover(side: isTabletLayout ? 420 : 320)
                .frame(maxWidth: .infinity)
                NowPlayingTrackHeader(
                    track: track, detail: detail, compact: false, isFavorite: isFavorite,
                    favoriteIsUpdating: false, palette: palette, onFavorite: { isFavorite.toggle() },
                    isTabletLayout: isTabletLayout
                ) { EmptyView() }
                .padding(.top, 26)
                NowPlayingMetadata(track: track, detail: detail, albumTrackCount: 12, color: palette.primaryText)
                    .padding(.top, 10)
                HStack {
                    Button("Previous song") { index = (index + tracks.count - 1) % tracks.count }
                    Spacer()
                    Button("Next song") { index = (index + 1) % tracks.count }
                }
                .buttonStyle(.bordered)
                .padding(.top, 26)
            }
            .padding(28)
        }
        .foregroundStyle(palette.primaryText)
        .background(palette.background)
        .preferredColorScheme(.dark)
    }
}

#Preview("Cover · Song changes") {
    NowPlayingCoverPreview()
}

#Preview("Cover · iPad liner notes", traits: .fixedLayout(width: 600, height: 800)) {
    NowPlayingCoverPreview(isTabletLayout: true, showsNotes: true)
}

#Preview("Cover · Accessibility") {
    NowPlayingCoverPreview(showsNotes: true)
        .dynamicTypeSize(.accessibility5)
}

#if DEBUG
/// `-SongbirdDebugCoverLog YES`: what the big cover does with each song change, beside the artwork's own wait log.
enum ArtworkCoverDebug {
    static let isOn = UserDefaults.standard.bool(forKey: "SongbirdDebugCoverLog")

    static func note(_ text: String) {
        guard isOn else { return }
        print(
            "COVERLOG \(String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))) cover: \(text)"
        )
    }
}
#endif
