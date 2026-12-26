import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI
import UniformTypeIdentifiers

struct SearchStartContent: View {
    let recent: [SearchRecent]
    /// The first years of the decades the library has albums from. Empty offline: a decade is asked of the server, and
    /// downloads keep no year to list by.
    var decades: [Int] = []
    /// Random picks from the library; an empty list leaves its section out.
    var genres: [String] = []
    var albums: [AlbumSummary] = []
    var artists: [ArtistSummary] = []
    let supportsLyricsSearch: Bool
    let clear: @MainActor () -> Void
    let openRecent: @MainActor (SearchRecent) -> Void
    let openDecade: @MainActor (Decade) -> Void
    let openGenre: @MainActor (MusicGenre) -> Void
    var openGenres: @MainActor () -> Void = {}
    let openLyrics: @MainActor () -> Void
    var showsTitle = true
    /// The server opens what a pasted streaming-service link names.
    var supportsLinks = false
    /// Searches for a link pasted from the clipboard.
    var pasteLink: @MainActor (String) -> Void = { _ in }
    /// Whether the clipboard holds a link, as a link or as text that is one. Asking only whether it does shows no
    /// "Allow paste?" prompt; the link itself is read through the system's own Paste button.
    @State private var clipboardHasLink = UIPasteboard.general.hasURLs
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The "Can't remember the name?" tip was closed on this iPhone.
    @AppStorage("search.hidesLyricsTip") private var hidesLyricsTip = false

    var body: some View {
        content
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await checkClipboard()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
                Task { await checkClipboard() }
            }
            .animation(reduceMotion ? nil : .snappy, value: clipboardHasLink)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                let showsLink = supportsLinks && clipboardHasLink
                let showsTip = supportsLyricsSearch && !hidesLyricsTip
                if showsLink, showsTip, widePage != nil, !dynamicTypeSize.isAccessibilitySize {
                    HStack(spacing: 12) {
                        pasteLinkCard
                        lyricsCard
                    }
                    // Both take the taller one's height.
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, pageMargin)
                    .transition(.opacity)
                } else {
                    if showsLink {
                        pasteLinkCard
                            .padding(.horizontal, pageMargin)
                            .transition(.opacity)
                    }
                    if showsTip {
                        lyricsCard
                            .padding(.horizontal, pageMargin)
                            .transition(.opacity)
                    }
                }

                if !recent.isEmpty {
                    recentSection
                        .transition(.opacity)
                }

                if !genres.isEmpty || !decades.isEmpty {
                    browseSection
                        .transition(.opacity)
                }

                if !albums.isEmpty {
                    shelf(String(localized: "Rediscover")) {
                        ForEach(albums) { SearchStartAlbumTile(album: $0) }
                    }
                    .transition(.opacity)
                }

                if !artists.isEmpty {
                    shelf(String(localized: "Artists")) {
                        ForEach(artists) { SearchStartArtistTile(artist: $0) }
                    }
                    .transition(.opacity)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 20)
            .phoneLandscapeReadingWidth()
            .frame(maxWidth: .infinity)
            // Each of those sections fades in as it loads. The recent searches are saved settings, which change
            // outside the Clear button's own animation, so their going is animated from here: they fade out and
            // what is under them slides up.
            .animation(
                reduceMotion ? nil : SongbirdMotion.large,
                value: [
                    recent.isEmpty, decades.isEmpty, genres.isEmpty, albums.isEmpty, artists.isEmpty, hidesLyricsTip,
                ]
            )
        }
        .scrollDismissesKeyboard(.immediately)
        .modifier(SearchStartTitle(isVisible: showsTitle))
    }

    /// The tip can be closed for good, so it doesn't keep taking vertical space.
    /// Lyrics are still searched from the search field and its Lyrics tab.
    private var lyricsCard: some View {
        HStack(spacing: 0) {
            lyricsTipButton
            Button {
                withAnimation(reduceMotion ? nil : SongbirdMotion.large) { hidesLyricsTip = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide this tip")
        }
        .frame(maxHeight: widePage == nil ? nil : .infinity)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.card))
    }

    private var pasteLinkCard: some View {
        // At the largest sizes the button takes a line of its own; beside it the words broke letter by letter.
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Image(systemName: "link")
                .font(.title3.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(SongbirdColor.onAccent)
                .frame(width: 36, height: 36)
                .background(SongbirdColor.accent, in: .rect(cornerRadius: SongbirdRadius.coverRow))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("You copied a link")
                    .font(.subheadline.weight(.semibold))
                Text("Paste it to open the song, album or artist it names.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A link copied from a share sheet is a link; one copied out of a message is text.
            PasteButton(supportedContentTypes: [.url, .plainText]) { providers in
                guard let provider = providers.first else { return }
                Task { @MainActor in
                    if let link = await Self.link(from: provider) { pasteLink(link) }
                }
            }
            .labelStyle(.titleAndIcon)
            .buttonBorderShape(.capsule)
            .tint(SongbirdColor.accent)
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 12)
        .frame(maxHeight: widePage == nil ? nil : .infinity)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.card))
    }

    private func checkClipboard() async {
        guard supportsLinks else { return }
        let pasteboard = UIPasteboard.general
        if pasteboard.hasURLs {
            clipboardHasLink = true
        } else if pasteboard.hasStrings,
            let found = try? await pasteboard.detectedPatterns(for: [\UIPasteboard.DetectedValues.probableWebURL])
        {
            clipboardHasLink = !found.isEmpty
        } else {
            clipboardHasLink = false
        }
    }

    private static func link(from provider: NSItemProvider) async -> String? {
        if provider.canLoadObject(ofClass: URL.self) {
            let url = await withCheckedContinuation { (done: CheckedContinuation<URL?, Never>) in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
            }
            if let url { return url.absoluteString }
        }
        guard provider.canLoadObject(ofClass: String.self) else { return nil }
        let text = await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
            _ = provider.loadObject(ofClass: String.self) { text, _ in done.resume(returning: text) }
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.flatMap { $0.isEmpty ? nil : $0 }
    }

    private var lyricsTipButton: some View {
        Button(action: openLyrics) {
            HStack(spacing: 12) {
                Image(systemName: "quote.bubble")
                    .font(.title3.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(SongbirdColor.onAccent)
                    .frame(width: 36, height: 36)
                    .background(SongbirdColor.accent, in: .rect(cornerRadius: SongbirdRadius.coverRow))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Can't remember the name?")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Type a line you remember from the lyrics.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 14)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .accessibilityLabel("Can't remember the name? Type a line you remember from the lyrics.")
        .accessibilityHint("Search lyrics")
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(String(localized: "Recent")) {
                SectionHeadingAction(
                    title: String(localized: "Clear"), spokenTitle: String(localized: "Clear recent searches"),
                    alignment: .trailing
                ) { clear() }
            }
            sideways(spacing: 10) {
                ForEach(recent, id: \.identity) { entry in
                    let song = lovedSong(for: entry)
                    Button {
                        openRecent(entry)
                    } label: {
                        SearchRecentCard(entry: entry)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight, isEnabled: usesTabletLayout)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(entry.displayTitle), \(entry.displaySubtitle)")
                    .saysWhilePlaying(song?.track)
                    .accessibilityHint(accessibilityHint(for: entry))
                    .modifier(RecentMenu(hit: entry.hit))
                }
            }
        }
    }

    /// The library's own ways in: its decades, and genres with a picture each.
    private var browseSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(String(localized: "Browse")) {
                if !genres.isEmpty {
                    SectionHeadingAction(title: String(localized: "All genres"), alignment: .trailing) { openGenres() }
                }
            }
            if !decades.isEmpty {
                // On a wide page they all fit, and end where the tiles under them do. One or two would be bars.
                Group {
                    if decades.count > 2 {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { decadeTiles(fillRow: true) }
                                .padding(.horizontal, pageMargin)
                            sideways(spacing: 10) { decadeTiles(fillRow: false) }
                        }
                    } else {
                        sideways(spacing: 10) { decadeTiles(fillRow: false) }
                    }
                }
                .padding(.bottom, genres.isEmpty ? 0 : 2)
            }
            if !genres.isEmpty {
                let looks = GenreArt.looks(for: genres)
                BrowseTileGrid(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize) {
                    ForEach(Array(zip(genres, looks)), id: \.0) { name, look in
                        let genre = MusicGenre(name: name)
                        Button {
                            openGenre(genre)
                        } label: {
                            LibraryGenreTile(genre: genre, look: look)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
                    }
                }
                .padding(.horizontal, pageMargin)
            }
        }
    }

    /// A section's name with its action at the page's margin.
    private func heading<Action: View>(_ title: String, @ViewBuilder action: () -> Action) -> some View {
        HStack {
            SectionHeading(title: title)
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, pageMargin)
    }

    private func decadeTiles(fillRow: Bool) -> some View {
        ForEach(Array(decades.enumerated()), id: \.element) { index, year in
            let decade = Decade(startYear: year)
            Button {
                openDecade(decade)
            } label: {
                DecadeTile(
                    decade: decade, color: BrowseTileColor.decades[index % BrowseTileColor.decades.count],
                    fillsRow: fillRow)
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        }
    }

    /// A titled row that scrolls sideways: the album and artist tiles.
    private func shelf<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: title)
                .padding(.horizontal, pageMargin)
            sideways(spacing: 12, content: content)
        }
    }

    private func sideways<Content: View>(spacing: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: spacing) { content() }
                .padding(.horizontal, pageMargin)
        }
        .scrollIndicators(.hidden)
    }

    private func lovedSong(for entry: SearchRecent) -> LibraryTrack? {
        guard let hit = entry.hit, case .song(let song) = hit else { return nil }
        return song
    }

    private func accessibilityHint(for entry: SearchRecent) -> String {
        switch entry.kind {
        case .query: String(localized: "Run this search again")
        case .song: String(localized: "Play this song")
        case .album, .artist, .playlist: String(localized: "Open this result")
        }
    }
}

/// The menu a recent song or album has everywhere else, by holding its card. A row of cards that scrolls sideways has no
/// swipes of its own.
private struct RecentMenu: ViewModifier {
    let hit: SearchHit?

    @ViewBuilder func body(content: Content) -> some View {
        switch hit {
        case .song(let song): content.songContextMenu(song, loadsFavorite: true, swipes: [])
        case .album(let album): content.albumContextMenu(album)
        case .artist, .playlist, nil: content
        }
    }
}

private struct SearchStartTitle: ViewModifier {
    let isVisible: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isVisible { content.modifier(RootTabTitle(title: "Search", staysInBar: true)) } else { content }
    }
}
