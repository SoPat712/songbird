import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The artist page's rows of covers. The name of each opens all of them on a page of their own.
enum ArtistShelf: Hashable {
    case albums, singles, appearsOn

    var title: String {
        switch self {
        case .albums: String(localized: "Albums")
        case .singles: String(localized: "Singles & EPs")
        case .appearsOn: String(localized: "Appears on")
        }
    }

    func pageTitle(_ artist: ArtistSummary) -> String {
        let name = MediaTitleFormatting.artist(artist.name)
        return switch self {
        case .albums: String(localized: "\(name) · Albums")
        case .singles: String(localized: "\(name) · Singles & EPs")
        case .appearsOn: String(localized: "\(name) · Appears on")
        }
    }

    func spokenCount(_ count: Int) -> String {
        switch self {
        case .albums: AlbumFormatting.albumCount(count)
        case .singles, .appearsOn: AlbumFormatting.releaseCount(count)
        }
    }
}

struct ArtistAlbumsPage: Hashable {
    let artist: ArtistSummary
    let shelf: ArtistShelf
    let albums: [AlbumSummary]
    let source: LibrarySourceID
    /// The albums of one service, which open as that service has them.
    var isAtService = false
}

struct ArtistAlbumsView: View {
    let page: ArtistAlbumsPage
    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let source = accounts.currentLibrarySource
        ArtistAlbumsContent(artist: page.artist, shelf: page.shelf, albums: page.albums)
            .environment(
                \.onPhoneIndex,
                OfflinePages.isOffline(accounts: accounts)
                    ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil
            )
            .environment(\.opensAlbumsAtService, page.isAtService)
            .task(id: source) {
                // A new address or music library is the same artist's page; another account's isn't.
                if source.accountID != page.source.accountID { dismiss() }
            }
    }
}

/// The order of the releases on one of an artist's pages.
enum ArtistReleaseSort: String, CaseIterable {
    case newest, oldest, title

    static let key = "artist.releases.sort"

    var name: String {
        switch self {
        case .newest: String(localized: "Newest first", comment: "Library sort order.")
        case .oldest: String(localized: "Oldest first", comment: "Library sort order.")
        case .title: String(localized: "Title", comment: "Library sort order.")
        }
    }

    /// Releases that compare the same keep the server's order, and those without a year come last either way.
    func sorted(_ albums: [AlbumSummary]) -> [AlbumSummary] {
        albums.enumerated().sorted { left, right in
            switch self {
            case .newest, .oldest:
                if left.element.year != right.element.year {
                    guard let leftYear = left.element.year else { return false }
                    guard let rightYear = right.element.year else { return true }
                    return self == .newest ? leftYear > rightYear : leftYear < rightYear
                }
            case .title:
                let order = MediaTitleFormatting.album(left.element.title)
                    .localizedStandardCompare(MediaTitleFormatting.album(right.element.title))
                if order != .orderedSame { return order == .orderedAscending }
            }
            return left.offset < right.offset
        }.map(\.element)
    }
}

struct ArtistAlbumsContent: View {
    let artist: ArtistSummary
    var shelf = ArtistShelf.albums
    let albums: [AlbumSummary]
    /// The same choice as on Albums: these are its covers, for one artist.
    @AppStorage(CoverLayout.albumsKey) private var chosenLayout = CoverLayout.large
    @AppStorage(ArtistReleaseSort.key) private var sort = ArtistReleaseSort.newest
    /// Only the listener's own albums. It isn't remembered: the next artist would seem to have made less.
    @State private var showsLibraryOnly = false
    @State private var place = CoverPlace()
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(\.opensAlbumsAtService) private var opensAtService

    private var layout: CoverLayout {
        chosenLayout.drawn(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }
    /// There is something to choose where the page holds the library's albums and a service's.
    private var mixesSources: Bool {
        let own = albums.count(where: Self.isInLibrary)
        return own > 0 && own < albums.count
    }
    private var shown: [AlbumSummary] {
        sort.sorted(showsLibraryOnly && mixesSources ? albums.filter(Self.isInLibrary) : albums)
    }

    private static func isInLibrary(_ album: AlbumSummary) -> Bool {
        !album.id.hasPrefix("ext-") && !album.id.hasPrefix("alb_")
    }

    var body: some View {
        let shown = shown
        GeometryReader { geometry in
            ScrollViewReader { scroll in
                page(shown, width: geometry.size.width - 2 * pageMargin)
                    .keepsCoverPlace(place, layout: layout, ids: { shown.map(\.id) }, scroll: scroll)
            }
        }
        .background(Color(.systemBackground))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { layoutMenu }
        }
        .navigationTitle(shelf.pageTitle(artist))
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private var layoutMenu: some View {
        CoverLayoutMenu("View and sort albums", layout: $chosenLayout, currentChoice: sort.name) {
            CoverMenuChoices(
                title: "Sort by", selection: $sort, choices: Array(ArtistReleaseSort.allCases), name: \.name)
            if mixesSources {
                CoverMenuChoices(
                    title: "Show", selection: $showsLibraryOnly, choices: [false, true],
                    name: { $0 ? String(localized: "In your library") : String(localized: "Everything") })
            }
        }
    }

    private func page(_ shown: [AlbumSummary], width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LibraryPageHeader(
                    title: shelf.pageTitle(artist), count: shown.count, spokenCount: shelf.spokenCount(shown.count))
                LazyVGrid(
                    columns: layout.columns(
                        width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize),
                    alignment: .leading, spacing: layout.rowSpacing
                ) {
                    ForEach(shown) { album in
                        NavigationLink(value: album.page(atService: opensAtService)) { tile(album) }
                            .buttonStyle(.plain)
                            .albumContextMenu(album)
                            .accessibilityLabel(
                                "\(MediaTitleFormatting.album(album.title)), \(AlbumFormatting.artistAndYear(album))"
                            )
                            .prefetchExternalAlbum(id: album.id)
                            .offlineDimmed(
                                onPhone.map { !$0.holds(album: album) } ?? false,
                                opening: album.page(atService: opensAtService))
                    }
                }
                .scrollTargetLayout()
                .animation(reduceMotion ? nil : SongbirdMotion.large, value: layout)
                .animation(reduceMotion ? nil : SongbirdMotion.list, value: shown.map(\.id))
                .padding(.horizontal, pageMargin)
            }
            .padding(.bottom, 20)
        }
    }

    /// The page is about one artist, so a cover says its year, and on Appears on whose release it is.
    private func tile(_ album: AlbumSummary) -> some View {
        let year = album.year.map { $0.formatted(.number.grouping(.never)) } ?? ""
        let lead = shelf == .appearsOn ? AlbumFormatting.leadArtist(album) : ""
        return CoverTile(
            title: MediaTitleFormatting.album(album.title),
            subtitle: [lead, year].filter { !$0.isEmpty }.joined(separator: " · "),
            shortSubtitle: lead.isEmpty ? year : lead, layout: layout
        ) { corner in
            ArtworkImage(url: album.artworkURL, item: album.id, cornerRadius: corner, placeholder: .album)
        }
        .hoverEffect(.lift, isEnabled: usesTabletLayout)
        .accessibilityElement(children: .combine)
    }
}
