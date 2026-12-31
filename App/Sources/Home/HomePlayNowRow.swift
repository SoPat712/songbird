import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The cards that start music with a tap, in a row that scrolls where they don't all fit.
struct HomePlayNowRow: View {
    /// Nil draws the shapes of the cards, while they load or offline with nothing saved.
    let cards: [HomePlayNowCard]?
    /// Between the margins, on a page wide enough for the cards to share it. Nil on an upright phone.
    var room: CGFloat?
    /// The first card's place as Home appears.
    var firstSlot = 0
    var play: @MainActor (HomePlayNowCard) -> Void = { _ in }
    @Environment(\.pageMargin) private var pageMargin
    /// Follows the text, so that each name keeps to one line.
    @ScaledMetric(relativeTo: .subheadline) private var leastWidth: CGFloat = 150

    private static let spacing: CGFloat = 10
    /// The four cards of any server.
    private static let shapes = 4

    private var count: Int { cards?.count ?? Self.shapes }

    /// The width of cards that share the page, or nil where the row has to scroll.
    private var sharedWidth: CGFloat? {
        guard let room else { return nil }
        let width = WidePage.columnWidth(in: room, columns: count, spacing: Self.spacing)
        return width >= leastWidth ? min(width, 2 * leastWidth) : nil
    }

    var body: some View {
        if let sharedWidth {
            HStack(alignment: .top, spacing: Self.spacing) { tiles(width: sharedWidth) }
                .padding(.horizontal, pageMargin)
        } else {
            ScrollView(.horizontal) {
                ShelfStack(spacing: Self.spacing) { tiles(width: leastWidth) }
                    .padding(.horizontal, pageMargin)
            }
            .shelfHeight()
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .contentShape(.rect)
        }
    }

    @ViewBuilder
    private func tiles(width: CGFloat) -> some View {
        if let cards {
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                HomePlayNowTile(card: card) { play(card) }
                    .frame(width: width)
                    .revealSlot(firstSlot + index)
            }
        } else {
            ForEach(0..<Self.shapes, id: \.self) { _ in
                RoundedRectangle(cornerRadius: SongbirdRadius.playCard)
                    .fill(Color(.systemGray5))
                    .frame(width: width, height: HomePlayNowTile.height)
            }
        }
    }
}

/// One card. It alone asks the player and the starter what is going on, so a song starting draws a few cards again and
/// not Home.
private struct HomePlayNowTile: View {
    static let height: CGFloat = 92

    let card: HomePlayNowCard
    let play: @MainActor () -> Void
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(HomePlayNowStarter.self) private var starter: HomePlayNowStarter?
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var detailSize: CGFloat = 12

    /// A tap plays a mix's card, so its page opens from the menu of a long press and from VoiceOver's actions.
    private var openMix: (@MainActor () -> Void)? {
        guard case .mix(let mix) = card.music, let router else { return nil }
        return { router.show(mix) }
    }

    private var detail: String? { card.detail.map { HomeFormatting.playNowDetail($0, locale: locale) } }

    var body: some View {
        let isLoading = starter?.loadingCard == card.id
        let isCurrent = player?.queue.context == card.context
        let isPlaying = isCurrent && player?.isPlaying == true
        Button(action: play) { label(isLoading: isLoading, isPlaying: isPlaying) }
            .buttonStyle(.plain)
            .hoverEffect(.lift, isEnabled: usesTabletLayout)
            .modifier(OpensMix(open: openMix))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits([.isButton, .startsMediaSession])
            .accessibilityLabel([card.title, detail].compactMap { $0 }.joined(separator: ", "))
            .accessibilityValue(value(isLoading: isLoading, isCurrent: isCurrent, isPlaying: isPlaying))
            .accessibilityActions {
                if let openMix { Button("Open mix", action: openMix) }
            }
    }

    private func value(isLoading: Bool, isCurrent: Bool, isPlaying: Bool) -> String {
        if isLoading { return String(localized: "Loading") }
        guard isCurrent else { return "" }
        return isPlaying ? String(localized: "Now playing") : String(localized: "Paused")
    }

    private func label(isLoading: Bool, isPlaying: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Image(systemName: card.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .padding(.top, 3)
                Spacer(minLength: 8)
                HomePlayGlyph(isLoading: isLoading, isPlaying: isPlaying, size: 30)
            }
            Spacer(minLength: 6)
            Text(card.title)
                .font(.system(size: titleSize, weight: .bold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            if let detail {
                Text(detail)
                    .font(.system(size: detailSize))
                    .opacity(0.85)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            }
        }
        .foregroundStyle(.white)
        .padding(EdgeInsets(top: 9, leading: 13, bottom: 11, trailing: 9))
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
        .background {
            // Shows without a cover, and until its colors are there. The view of them has no size of its own then.
            Color(red: 0.23, green: 0.23, blue: 0.26)
                .overlay { CoverGroundView(url: card.artworkURL, ground: .card) }
        }
        .clipShape(.rect(cornerRadius: SongbirdRadius.playCard, style: .continuous))
        .contentShape([.interaction, .contextMenuPreview], .rect(cornerRadius: SongbirdRadius.playCard))
    }
}

/// The menu of a mix's card.
private struct OpensMix: ViewModifier {
    let open: (@MainActor () -> Void)?

    func body(content: Content) -> some View {
        if let open {
            content.contextMenu { Button("Open mix", systemImage: "waveform", action: open) }
        } else {
            content
        }
    }
}

/// The round white play button on Home's cards.
struct HomePlayGlyph: View {
    var isLoading = false
    var isPlaying = false
    var size: CGFloat = 44
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isLoading {
                LoadingDots(size: size < 44 ? .mini : .small, color: .black)
                    .transition(.opacity)
            } else {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: (size * 0.41).rounded()))
                    .foregroundStyle(.black)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoading)
        .frame(width: size, height: size)
        .background(.white.opacity(0.92), in: .circle)
        .shadow(color: .black.opacity(size < 44 ? 0 : 0.25), radius: 6, y: 4)
        .accessibilityHidden(true)
    }
}

/// Starts the music of the Play now cards.
@MainActor
@Observable
final class HomePlayNowStarter {
    /// The card whose songs are being read.
    private(set) var loadingCard: HomePlayNowCard.ID?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(loadingCard: HomePlayNowCard.ID? = nil) { self.loadingCard = loadingCard }

    /// Plays the card's songs, or pauses and resumes them when they are what is playing.
    func play(
        _ card: HomePlayNowCard, accounts: AccountManager, player: PlayerController,
        coordinator: LibraryPlaybackCoordinator, onFailure: @escaping @MainActor () -> Void
    ) {
        guard loadingCard != card.id else { return }
        if player.queue.context == card.context, player.currentTrack != nil {
            player.togglePlayPause()
            return
        }
        task?.cancel()
        loadingCard = nil
        if let songs = card.songs ?? card.knownSongs {
            player.play(songs, context: card.context, shuffle: card.isShuffled)
            return
        }
        guard let library = accounts.currentMusicConnection?.musicLibrary else { return }
        let source = accounts.currentLibrarySource
        // Taken before the songs are read, so something else started meanwhile stays.
        let token = player.beginPlaybackRequest()
        loadingCard = card.id
        task = Task {
            defer { if !Task.isCancelled { loadingCard = nil } }
            @MainActor func isWanted() -> Bool {
                !Task.isCancelled && accounts.currentLibrarySource.library == source.library
                    && player.playbackRequestToken == token
            }
            do {
                if card.music == .allSongs {
                    let first = try await library.shuffleStart(sort: .title)
                    guard isWanted() else { return }
                    let tracks = first.songs.map(\.track)
                    guard !tracks.isEmpty else { return onFailure() }
                    player.play(tracks, context: card.context, shuffle: true, requestToken: token)
                    coordinator.continueLoading(
                        library: library, offset: first.nextStartIndex, total: first.total,
                        seen: Set(tracks.map(\.id)), context: card.context, accounts: accounts, player: player,
                        requestToken: token
                    ) { if isWanted() { onFailure() } }
                } else {
                    let tracks = try await Self.songs(of: card, in: library)
                    guard isWanted() else { return }
                    guard !tracks.isEmpty else { return onFailure() }
                    player.play(tracks, context: card.context, shuffle: card.isShuffled, requestToken: token)
                }
            } catch {
                if isWanted() { onFailure() }
            }
        }
    }

    private static func songs(
        of card: HomePlayNowCard, in library: any MusicLibraryClient
    ) async throws -> [PlayableTrack] {
        switch card.music {
        case .mix(let mix):
            return mix.tracks
        case .favorites:
            let first = try await library.favoriteSongs(startIndex: 0, limit: 200)
            return await FavoritesShuffle.tracks(
                loaded: first.songs.map(\.track), nextStartIndex: first.songs.count, total: first.total
            ) { try await library.favoriteSongs(startIndex: $0, limit: 200).songs.map(\.track) }
        case .notHeardLately(let found):
            return try await library.songsNotHeardLately(found, now: .now)
        case .newest(let albumIDs):
            return try await library.albumSongs(ids: albumIDs).map(\.track)
        case .allSongs:
            return []
        }
    }
}
