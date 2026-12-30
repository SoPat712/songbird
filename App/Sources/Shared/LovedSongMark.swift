import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Marks a favorite song with a grey star in the existing leading gutter without changing the row's layout.
struct LovedSongMark: ViewModifier {
    let song: LibraryTrack?
    var gutterWidth: CGFloat = 20
    /// Zero centers the star in a gutter as wide as the row's leading margin (exactly centered
    /// between the row and the screen's edge).
    var contentInset: CGFloat = 0
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.songSelectionLead) private var selectionLead
    @Environment(\.widePage) private var widePage
    @State private var downloads = DownloadManager.shared

    /// A wide page's margin is wider than the star needs. Centered in it the star stood away from its song, halfway to
    /// the page's edge or to the next column; it keeps the same small distance to its row everywhere instead.
    private var gutter: CGFloat { widePage == nil ? gutterWidth : min(gutterWidth, 20) }

    @ViewBuilder
    func body(content: Content) -> some View {
        if let song {
            let isLoved = Self.debugShowsEveryStar || (factsStore?.isFavorite(for: song.id) ?? song.isFavorite)
            content
                // Before the star is laid over the row: after it, the star would carry the value too.
                .accessibilityValue(accessibilityValue(for: song, isLoved: isLoved))
                .overlay(alignment: .leading) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9.5))
                        // Grey, as Apple Music marks a favorite: black stood out more than the song's own title.
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .frame(width: gutter)
                        .offset(
                            x: (contentInset - gutter - selectionLead) * (layoutDirection == .rightToLeft ? -1 : 1)
                        )
                        .opacity(isLoved ? 1 : 0)
                        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoved)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .task(
                    id: LovedSongFactsRequest(
                        itemId: song.id, generation: factsStore?.generation,
                        isPlaceholder: redactionReasons.contains(.placeholder)
                    )
                ) {
                    // Stand-in rows of a loading screen name no song (`SongRowAccessories`).
                    guard !redactionReasons.contains(.placeholder) else { return }
                    factsStore?.request([song.id])
                }
        } else {
            content
        }
    }

    /// `-SongbirdDebugStars`: every song shows its star, to check where the star sits in a fixture.
    private static let debugShowsEveryStar: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStars")
        #else
        false
        #endif
    }()

    private func accessibilityValue(for song: LibraryTrack, isLoved: Bool) -> String {
        var parts: [String] = []
        if isLoved { parts.append(String(localized: "Favorite")) }
        // Keep the source and download value supplied by the song's action menu.
        let facts = factsStore?.facts(for: song.id)
        if let provider = factsStore?.source(for: facts).provider {
            parts.append(String(localized: "Plays from \(provider.name)"))
        }
        if facts?.isExternal == true {
            if facts?.keep.state == .kept { parts.append(String(localized: "Copy kept on your server")) }
            if facts?.keep.state == .inProgress { parts.append(String(localized: "Keeping a copy on your server")) }
        }
        if let accountId = accounts?.currentAccountId, downloads.accountId == accountId, downloads.isDownloaded(song.id)
        {
            parts.append(String(localized: "Downloaded"))
        }
        if facts?.explicit == true, song.isExplicit != true { parts.append(String(localized: "Explicit")) }
        return parts.joined(separator: ", ")
    }
}

private struct LovedSongFactsRequest: Hashable {
    let itemId: String
    let generation: UUID?
    let isPlaceholder: Bool
}

private struct LovedSongMarkPreview: View {
    @State private var factsStore = ItemFactsStore()
    private let song = LibraryTrack(
        track: PlayableTrack(id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 252),
        isFavorite: true
    )

    var body: some View {
        VStack(spacing: 16) {
            LibrarySongRow(song: song, subtitle: song.track.artist, play: {}, showsContextMenu: false)
            LibrarySongRow(
                song: LibraryTrack(
                    track: PlayableTrack(id: "kindling", title: "Kindling", artist: "The Lantern Choir", duration: 238)),
                subtitle: "The Lantern Choir", play: {}, showsContextMenu: false
            )
            Button("Toggle love") {
                factsStore.setFavorite(!(factsStore.isFavorite(for: song.id) ?? song.isFavorite), for: song.id)
            }
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel("Toggle love for Two Moons Over Ohio")
        }
        .padding(20)
        .environment(factsStore)
    }
}

#Preview("Loved songs") {
    LovedSongMarkPreview()
}

#Preview("Loved songs · Large text") {
    LovedSongMarkPreview()
        .dynamicTypeSize(.accessibility5)
}
