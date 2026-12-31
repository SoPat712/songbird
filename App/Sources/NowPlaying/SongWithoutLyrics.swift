import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// What stands in the lyrics' place for a song without any: the words that say so, the song that comes next and, where
/// the page has the room, a few facts about this one. The words alone left that part of the page empty.
struct SongWithoutLyrics: Equatable {
    var track: PlayableTrack
    var detail: SongDetail?
    var next: QueueEntry?
    /// The song after that one, whose colors are made ready while the card shows.
    var following: PlayableTrack?
    /// With Repeat One the next song comes only with Skip.
    var waitsForSkip = false
    /// Upright, the card fills the room under the cover; beside the cover it left half of it empty.
    var showsFacts = false
    var offer: LrclibOffer?

    var isEmpty: Bool { next == nil && !showsFacts && offer == nil }
    /// The offer takes the card's place: together they are higher than the room under the cover.
    var card: QueueEntry? { offer == .switchOn ? nil : next }
}

struct SongWithoutLyricsView: View {
    let content: SongWithoutLyrics
    let color: Color
    let onSkip: @MainActor () -> Void
    var onOffer: @MainActor (LrclibOffer, Bool) -> Void = { _, _ in }
    /// The next song's length left, for fixtures without a player.
    var sampleRemaining: TimeInterval?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale

    /// As wide as Up next's card on a phone; a wider pane has it in its middle.
    private static let widest: CGFloat = 460

    var body: some View {
        let facts = facts
        VStack(alignment: content.showsFacts ? .leading : .center, spacing: 0) {
            HStack(spacing: 10) {
                Text("No lyrics for this song")
                    .foregroundStyle(color.dimmed(0.6))
                if content.offer == .bringBack {
                    Button {
                        onOffer(.bringBack, true)
                    } label: {
                        Text("Use LRCLIB")
                            .fontWeight(.semibold)
                            .foregroundStyle(color)
                            .contentShape(.rect.inset(by: -12))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                }
            }
            .font(.subheadline)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.bottom, content.card == nil ? 12 : 4)
            if content.offer == .switchOn {
                LrclibOfferView(color: color) { onOffer(.switchOn, $0) }
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
            if let next = content.card {
                QueueNextCard(
                    entry: next, following: content.following, color: color, waitsForSkip: content.waitsForSkip,
                    page: .lyrics, onJump: onSkip,
                    showsSongMenu: accounts != nil && player != nil && router != nil,
                    sampleRemaining: sampleRemaining
                )
                .environment(\.heldMenusAreDark, true)
            }
            if !facts.isEmpty {
                // As many as fit whole, the most telling first.
                ViewThatFits(in: .vertical) {
                    ForEach((1...facts.count).reversed(), id: \.self) { table(facts.prefix($0)) }
                    Color.clear.frame(height: 0)
                }
                .padding(.top, content.card != nil ? 6 : content.offer == .switchOn ? 16 : 0)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: Self.widest)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The song's details can come after the page: the card makes room for them.
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: facts)
    }

    private var facts: [LinerNotesFacts.Fact] {
        guard content.showsFacts, let detail = content.detail else { return [] }
        return LinerNotesFacts(detail: detail, track: content.track, now: .now, calendar: calendar, locale: locale)
            .mainFacts(locale: locale)
    }

    private func table(_ facts: ArraySlice<LinerNotesFacts.Fact>) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 7) {
            ForEach(facts, id: \.self) { fact in
                GridRow {
                    Text(fact.label).foregroundStyle(color.dimmed(0.6))
                    Text(fact.value).fontWeight(.semibold).foregroundStyle(color)
                }
                .lineLimit(1)
                .accessibilityElement(children: .combine)
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Lays the content out at its own size where the pane shows: the lyrics' layout around it is drawn smaller than it is.
struct SongWithoutLyricsPlace: ViewModifier {
    let pane: LyricsPaneStyle

    func body(content: Content) -> some View {
        let scale = max(0.01, pane.scale)
        content
            .frame(width: pane.size.width, height: pane.size.height)
            .scaleEffect(1 / scale, anchor: .topLeading)
            .frame(width: pane.size.width / scale, height: pane.size.height / scale, alignment: .topLeading)
            .padding(.leading, NowPlayingStageGeometry.lyricsLeading)
            // At the half size the pane reaches past the lyrics' own layout, and without the zeros it would push that
            // to the left.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    }
}
