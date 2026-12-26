import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI
import UniformTypeIdentifiers

struct SearchStartContent: View {
    let recent: [SearchRecent]
    /// Random picks from the library; an empty list leaves its section out.
    var genres: [String] = []
    var albums: [AlbumSummary] = []
    var artists: [ArtistSummary] = []
    let supportsLyricsSearch: Bool
    let clear: @MainActor () -> Void
    let openRecent: @MainActor (SearchRecent) -> Void
    let openDecade: @MainActor (Decade) -> Void
    let openGenre: @MainActor (MusicGenre) -> Void
    let openLyrics: @MainActor () -> Void
    var showsTitle = true
    /// Offline a decade's page can only fail: it is asked of the server, and downloads keep no year to list by.
    var showsDecades = true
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
    @ScaledMetric(relativeTo: .subheadline) private var chipFontSize = 14
    @ScaledMetric(relativeTo: .body) private var recentTitleSize = 16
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

                if showsDecades { decadesSection }

                // Under the decades, so nothing above moves when the library's picks arrive.
                if !genres.isEmpty {
                    genresSection
                        .transition(.opacity)
                }

                if !albums.isEmpty {
                    shelf(String(localized: "Rediscover"), spacing: 12) {
                        ForEach(albums) { SearchStartAlbumTile(album: $0) }
                    }
                    .transition(.opacity)
                }

                if !artists.isEmpty {
                    shelf(String(localized: "Artists"), spacing: 12) {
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
                value: [recent.isEmpty, genres.isEmpty, albums.isEmpty, artists.isEmpty, hidesLyricsTip]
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
        VStack(spacing: 4) {
            HStack {
                SectionHeading(title: String(localized: "Recent"))
                Spacer(minLength: 8)
                SectionHeadingAction(
                    title: String(localized: "Clear"), spokenTitle: String(localized: "Clear recent searches")
                ) { clear() }
                // This row keeps its full 44 points: the recent searches start right under it.
                .padding(.vertical, 8)
            }
            .padding(.horizontal, pageMargin)

            SongColumns(items: recent, id: \.identity) { _, entry in
                // A song is the same row as in every other list, with its marks and its menu; the other kinds
                // keep its measures, so the list is one column of covers and one of titles.
                HStack(spacing: 0) {
                    Button {
                        openRecent(entry)
                    } label: {
                        if let song = lovedSong(for: entry) {
                            SongRowLabel(song: song, subtitle: entry.displaySubtitle)
                        } else {
                            recentLabel(entry)
                        }
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight, isEnabled: usesTabletLayout)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(entry.displayTitle), \(entry.displaySubtitle)")
                    .saysWhilePlaying(lovedSong(for: entry)?.id ?? "")
                    .accessibilityHint(accessibilityHint(for: entry))
                    if let song = lovedSong(for: entry) {
                        SongRowMoreButton(song: song, loadsFavorite: true)
                    }
                }
                // The star first and its margin named, so it slides with a swiped row inside the card.
                .modifier(LovedSongMark(song: lovedSong(for: entry), gutterWidth: pageMargin))
                .modifier(SearchSongMenu(hit: entry.hit, loadsFavorite: true, swipeGutter: pageMargin))
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color(.separator))
                        .frame(height: 0.5)
                        .padding(.leading, 56)
                }
            }
        }
    }

    private var decadesSection: some View {
        shelf(String(localized: "Decades"), spacing: 8) {
            ForEach([2020, 2010, 2000, 1990, 1980], id: \.self) { year in
                let decade = Decade(startYear: year)
                Button {
                    openDecade(decade)
                } label: {
                    chip(decade.title)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(year.formatted(.number.grouping(.never)))s")
                .accessibilityHint("Browse albums from this decade")
            }
        }
    }

    private var genresSection: some View {
        shelf(String(localized: "Genres"), spacing: 8) {
            ForEach(genres, id: \.self) { name in
                let genre = MusicGenre(name: name)
                Button {
                    openGenre(genre)
                } label: {
                    chip(genre.title)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(genre.title)
                .accessibilityHint("Browse songs in this genre")
            }
        }
    }

    /// A titled row that scrolls sideways: the chips, and the album and artist tiles.
    private func shelf<Content: View>(
        _ title: String, spacing: CGFloat, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: title)
                .padding(.horizontal, pageMargin)

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: spacing) {
                    content()
                }
                .padding(.horizontal, pageMargin)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func chip(_ title: String) -> some View {
        Text(title)
            .font(.system(size: chipFontSize, weight: .bold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 36)
            .background(Color(.secondarySystemBackground), in: .capsule)
            .frame(minHeight: 44)
            .contentShape(.rect)
    }

    /// A recent search, album, artist or playlist, in the song row's measures.
    private func recentLabel(_ entry: SearchRecent) -> some View {
        HStack(spacing: 12) {
            if entry.kind == .query {
                Image(systemName: "magnifyingglass")
                    .font(.body)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .background(Color(.secondarySystemBackground), in: .circle)
                    .accessibilityHidden(true)
            } else {
                ArtworkImage(
                    url: entry.artworkURL, cornerRadius: entry.kind == .artist ? 22 : entry.cornerRadius,
                    placeholder: entry.placeholder
                )
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayTitle)
                    .font(.system(size: recentTitleSize, weight: .medium))
                    .foregroundStyle(.primary)
                Text(entry.displaySubtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 60)
        .contentShape(.rect)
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

private struct SearchStartTitle: ViewModifier {
    let isVisible: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isVisible { content.modifier(RootTabTitle(title: "Search", staysInBar: true)) } else { content }
    }
}
