import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

struct SearchSongRow: View {
    let song: LibraryTrack
    let origin: SearchResultOrigin?
    let open: @MainActor () -> Void
    @Environment(\.pageMargin) private var pageMargin

    private var subtitle: String {
        SongRowFormatting.subtitle(MediaTitleFormatting.artist(song.track.artist), duration: song.track.duration)
    }

    var body: some View {
        Button(action: open) {
            let artist = MediaTitleFormatting.artist(song.track.artist)
            SongRowLabel(song: song, subtitle: artist, besideAlbum: artist)
                .environment(\.searchedOrigin, origin)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            [
                MediaTitleFormatting.song(song.track.title),
                song.isExplicit == true ? String(localized: "Explicit") : nil, subtitle, origin?.alsoOnLabel,
            ].compactMap { $0 }.joined(separator: ", ")
        )
        .saysWhilePlaying(song.track)
        .accessibilityHint("Play song")
        // One menu for the long press, the …, the star and the swipes (`songRowMenus`).
        .songRowMenus(song, gutter: pageMargin)
        .foregroundStyle(.primary)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(.separator)).frame(height: 0.5)
                .padding(.leading, 56)
                .accessibilityHidden(true)
        }
    }
}

struct SearchArtistRow: View {
    let hit: SearchHit
    let origin: SearchResultOrigin?
    let open: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                ArtworkImage(url: hit.searchArtworkURL, cornerRadius: 22, placeholder: .person)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hit.displaySearchTitle)
                        .font(.system(size: titleSize, weight: .medium))
                    Text(hit.searchArtistSubtitle(origin))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if dynamicTypeSize.isAccessibilitySize {
                        SearchSourceBadge(hit: hit, origin: origin)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !dynamicTypeSize.isAccessibilitySize { SearchSourceBadge(hit: hit, origin: origin) }
                RowChevron()
                    // The sources of artists and songs stand under each other: a song's "…" takes as much room.
                    .frame(width: 19, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .frame(minHeight: 60)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(hit.displaySearchTitle), \(hit.searchArtistSubtitle(origin))")
        .accessibilityValue(hit.searchSourceLabel(origin))
        .accessibilityHint("Open artist")
        .modifier(SearchArtistLinkMenu(hit: hit, origin: origin))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(.separator)).frame(height: 0.5)
                .padding(.leading, 56)
                .accessibilityHidden(true)
        }
    }
}

struct SearchCoverTile: View {
    let hit: SearchHit
    let origin: SearchResultOrigin?
    var showsSource = false
    let open: @MainActor () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var gridTitleSize = 14
    @ScaledMetric(relativeTo: .caption) private var markSize = 16

    private var subtitle: String {
        if case .album(let album) = hit {
            let artist = MediaTitleFormatting.artist(album.artist)
            return album.year.map { "\(artist) · \($0.formatted(.number.grouping(.never)))" } ?? artist
        }
        if hit.searchIsLibrary { return String(localized: "Your library") }
        return origin?.mark(for: hit).name ?? String(localized: "Artist")
    }

    private var isAlbum: Bool {
        if case .album = hit { true } else { false }
    }

    private func sourceLabel(_ origin: SearchResultOrigin, text: String) -> some View {
        HStack(spacing: 4) {
            SongProviderIcon(provider: origin.mark(for: hit), size: markSize)
            Text(text)
                .lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    /// "Apple Music · 14 songs", "Your library · 2 songs": the count tells a partial library copy from the full one.
    private func sourceLine(_ origin: SearchResultOrigin) -> String {
        let place = hit.searchIsLibrary ? String(localized: "Your library") : origin.mark(for: hit).name
        guard case .album(let album) = hit, let count = album.songCount, count > 0 else { return place }
        let songs = String(AttributedString(localized: "^[\(count) song](inflect: true)").characters)
        return "\(place) · \(songs)"
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        ArtworkImage(
                            url: hit.searchArtworkURL, cornerRadius: hit.searchIsArtist ? 1_000 : SongbirdRadius.cover,
                            placeholder: hit.searchPlaceholder
                        )
                    }
                    .accessibilityHidden(true)
                Text(hit.displaySearchTitle)
                    .font(showsSource ? .system(size: gridTitleSize, weight: .semibold) : .footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                // Where the result is, in words beside its mark: a mark alone in the cover's corner was too small to
                // tell Apple Music from the library when the same album came from both.
                if showsSource, let origin, !isAlbum {
                    sourceLabel(origin, text: subtitle)
                } else {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsSource, let origin, isAlbum {
                    sourceLabel(origin, text: sourceLine(origin))
                }
            }
            // Its own height, so the cover is always as wide as the tile: offered the row's height, a tile with a
            // title or subtitle on more lines fitted its square into what was left, and one "charli" album drew
            // smaller than its neighbours (allstarr's search).
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(hit.displaySearchTitle), \(subtitle)")
        .accessibilityValue(isAlbum && origin != nil ? origin.map(sourceLine) ?? "" : hit.searchSourceLabel(origin))
        .accessibilityHint(hit.searchIsArtist ? String(localized: "Open artist") : String(localized: "Open album"))
        .modifier(SearchArtistLinkMenu(hit: hit, origin: origin))
        .modifier(SearchAlbumMenu(hit: hit))
        .prefetchExternalAlbum(id: hit.prefetchAlbumID)
    }
}

struct SearchTopResult: View {
    let hit: SearchHit
    let provider: SearchResultOrigin?
    let isLoading: Bool
    let open: @MainActor () -> Void
    let play: @MainActor () -> Void
    var previewPalette: ArtworkPalette? = nil
    /// The search was a pasted link, and this is what it names.
    var fromLink = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var label: String { fromLink ? hit.searchLinkLabel : hit.searchTopLabel }

    var body: some View {
        SearchArtworkCard(artworkURL: hit.searchArtworkURL, previewPalette: previewPalette) { foreground in
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(spacing: 14))
            layout {
                Button(action: open) {
                    layout {
                        ArtworkImage(
                            url: hit.searchArtworkURL, cornerRadius: hit.searchIsArtist ? 22 : SongbirdRadius.coverRow,
                            placeholder: hit.searchPlaceholder
                        )
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(label)
                                .font(.caption2.weight(.heavy))
                                .tracking(0.8)
                                .foregroundStyle(foreground.opacity(0.8))
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text(hit.displaySearchTitle).font(.title2.weight(.heavy))
                                if case .song(let song) = hit {
                                    SongTitleExplicitMark(itemId: song.id, isExplicit: song.isExplicit)
                                }
                            }
                            // Dozens of artists share a well-known title.
                            if let artist = hit.searchArtistName {
                                Text(artist).font(.subheadline.weight(.semibold)).padding(.bottom, 2)
                            }
                            SearchOriginLine(hit: hit, origin: provider, foreground: foreground)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Button(action: play) {
                    Group {
                        if isLoading {
                            LoadingDots(size: .small, color: .black)
                        } else {
                            Image(systemName: "play.fill").font(.body).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        }
                    }
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.92), in: .circle)
                    .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
                .accessibilityLabel("Play \(hit.displaySearchTitle)")
            }
            .foregroundStyle(foreground)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(hit.displaySearchTitle), \(hit.displaySearchSubtitle)")
        .accessibilityValue(isLoading ? String(localized: "Loading") : hit.searchSourceLabel(provider))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
        .accessibilityAction(named: Text("Play")) { if !isLoading { play() } }
        // A top song swipes like every song row: Add to Queue and the rest, as Settings › Swipe actions says.
        .modifier(SearchSongMenu(hit: hit))
        .modifier(SearchArtistLinkMenu(hit: hit, origin: provider))
        .prefetchExternalAlbum(id: hit.prefetchAlbumID ?? songAlbumID)
    }

    /// The album a song's card opens.
    private var songAlbumID: String? {
        guard case .song(let song) = hit else { return nil }
        return song.track.albumId
    }
}

private struct SearchOriginLine: View {
    let hit: SearchHit
    let origin: SearchResultOrigin?
    let foreground: Color
    @ScaledMetric(relativeTo: .footnote) private var markSize = 14

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                source
                linked
            }.fixedSize()
            VStack(alignment: .leading, spacing: 5) {
                source
                linked
            }
        }
        .font(.footnote)
        .foregroundStyle(foreground.dimmed(0.7))
    }

    private var source: some View {
        HStack(spacing: 5) {
            if let origin { SongProviderIcon(provider: origin.mark(for: hit), size: markSize) }
            Text(
                hit.searchIsLibrary
                    ? String(localized: "Your library") : origin?.mark(for: hit).name ?? hit.displaySearchSubtitle
            )
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var linked: some View {
        if let origin, !origin.logos(for: hit).isEmpty {
            HStack(spacing: 5) {
                // allstarr is none of the services, so its name isn't followed by the ones it is "also" on.
                if !origin.isJoined(hit) { Text("also on") }
                ForEach(origin.logos(for: hit), id: \.id) { SongProviderIcon(provider: $0, size: markSize) }
            }
        }
    }
}

struct SearchSourceBadge: View {
    let hit: SearchHit
    let origin: SearchResultOrigin?

    var body: some View {
        if let origin {
            HStack(spacing: 6) {
                SongProviderIcon(provider: origin.mark(for: hit), size: 24)
                let services = origin.logos(for: hit)
                if !services.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(services, id: \.id) { SongProviderIcon(provider: $0, size: 14) }
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }
}

struct SearchSongMenu: ViewModifier {
    let hit: SearchHit?
    var loadsFavorite = false
    var swipes: Set<SongSwipeSettings.Side> = [.leading, .trailing]
    /// The width of the margin the row's star stands in, when the star is attached before this menu.
    var swipeGutter: CGFloat = 0

    @ViewBuilder func body(content: Content) -> some View {
        if let hit, case .song(let song) = hit {
            content.songContextMenu(song, loadsFavorite: loadsFavorite, swipes: swipes, swipeGutter: swipeGutter)
        } else {
            content
        }
    }
}

/// An album found by search has the menu every album has.
struct SearchAlbumMenu: ViewModifier {
    let hit: SearchHit

    @ViewBuilder func body(content: Content) -> some View {
        if case .album(let album) = hit { content.albumContextMenu(album) } else { content }
    }
}

/// The source and linked services carried by one search result.
struct SearchResultOrigin: Equatable {
    let provider: AllstarrProvider
    var alsoOn: [AllstarrProvider] = []
    let source: SearchResultSource

    /// The linked services to show. One reached two ways (its own account and a relay) is one service to the listener.
    var shownAlsoOn: [AllstarrProvider] {
        var seen: Set<String> = [provider.name.lowercased()]
        return alsoOn.filter { seen.insert($0.name.lowercased()).inserted }
    }

    /// Found on several services and not in the library: no single service's, so it carries allstarr's mark, as the page
    /// it opens does, with the services' logos small beside it.
    func isJoined(_ hit: SearchHit) -> Bool { !hit.searchIsLibrary && !shownAlsoOn.isEmpty }

    /// The one mark of a result: the library's for what the listener owns, allstarr's for what several services have,
    /// otherwise the service's.
    func mark(for hit: SearchHit) -> AllstarrProvider {
        isJoined(hit) ? DetailServicesRow.serviceProvider(id: "allstarr", name: "allstarr") : provider
    }

    /// The small logos beside that mark.
    func logos(for hit: SearchHit) -> [AllstarrProvider] { combinedServices(isStreamed: !hit.searchIsLibrary) }

    /// allstarr's mark names no service, so the one a streamed result was found on comes first among the logos.
    func combinedServices(isStreamed: Bool) -> [AllstarrProvider] {
        let others = shownAlsoOn
        guard !others.isEmpty else { return [] }
        return isStreamed ? ([provider] + others).filter { $0.id != "allstarr" } : others
    }

    /// What VoiceOver says for those marks.
    var alsoOnLabel: String? {
        let others = shownAlsoOn
        guard !others.isEmpty else { return nil }
        return String(localized: "also on \(ListFormatter.localizedString(byJoining: others.map(\.name)))")
    }
}

extension SearchHit {
    var searchLinkLabel: String {
        switch self {
        case .song: String(localized: "FROM YOUR LINK · SONG")
        case .album: String(localized: "FROM YOUR LINK · ALBUM")
        case .artist: String(localized: "FROM YOUR LINK · ARTIST")
        case .playlist: String(localized: "FROM YOUR LINK · PLAYLIST")
        }
    }

    var searchTopLabel: String {
        switch self {
        case .song: String(localized: "TOP RESULT · SONG")
        case .album: String(localized: "TOP RESULT · ALBUM")
        case .artist: String(localized: "TOP RESULT · ARTIST")
        case .playlist: String(localized: "TOP RESULT · PLAYLIST")
        }
    }

    func searchArtistSubtitle(_ origin: SearchResultOrigin?) -> String {
        if searchIsLibrary { return String(localized: "Your library") }
        // A namesake is a same-named artist nothing ties to the library's. It isn't known to be someone else, which
        // "A different act on <service>" claimed.
        if let namesake = origin?.source.namesakes.first {
            return String(localized: "Could be your \(MediaTitleFormatting.artist(namesake.name))")
        }
        return String(localized: "Artist")
    }

    func searchSourceLabel(_ origin: SearchResultOrigin?) -> String {
        guard let origin else { return "" }
        if origin.isJoined(self) {
            let names = ListFormatter.localizedString(byJoining: origin.logos(for: self).map(\.name))
            return String(localized: "From \(names)")
        }
        let source =
            searchIsLibrary ? String(localized: "Your library") : String(localized: "From \(origin.provider.name)")
        let services = origin.shownAlsoOn
        guard !services.isEmpty else { return source }
        let linked = ListFormatter.localizedString(byJoining: services.map(\.name))
        return String(localized: "\(source), also on \(linked)")
    }

    var prefetchAlbumID: String? {
        guard case .album(let album) = self else { return nil }
        return album.id
    }
}
