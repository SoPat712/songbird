import DesignSystem
import Observation
import PlaybackEngine
import ServerKit
import SongbirdModels
import SwiftUI

extension QueueContext {
    var displayTitle: String {
        switch kind {
        case .album: MediaTitleFormatting.album(title)
        case .artist: MediaTitleFormatting.artist(title)
        case .playlist, .mix, .songs, .search: title
        }
    }
}

extension View {
    /// Keeps the navigation title for accessibility and back menus while the content shows it.
    func hiddenNavigationTitle() -> some View {
        modifier(HiddenNavigationTitle())
    }

    /// Every page a browsing stack can push. Each tab's NavigationStack root applies this once,
    /// so a row anywhere can push an album, artist, playlist, mix or decade by value.
    func browseDestinations() -> some View {
        // The root and every page pushed onto it, each on its own: a pushed page doesn't inherit what is set on the
        // root.
        keepsLayoutUnderPlayer()
            .measuresWidePage()
            // BrowseRouter's path is [AnyHashable], so SwiftUI looks pages up as AnyHashable,
            // not by their own types; one destination unwraps them.
            .navigationDestination(for: AnyHashable.self) {
                BrowseDestination(value: $0)
                    .toolbarBackground(.hidden, for: .navigationBar)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .keepsLayoutUnderPlayer()
                    .measuresPushedPage()
            }
    }

    /// `measuresWidePage` for a page opened from another one, whose title stands under its back button.
    func measuresPushedPage() -> some View {
        measuresWidePage().environment(\.isPushedPage, true)
    }
}

extension EnvironmentValues {
    /// A page opened from another one: its back button stands at the start of the bar.
    @Entry fileprivate var isPushedPage = false

    /// A Library page has its title in the bar, where Home has its own (`libraryTitleInBar`): on a tablet's wide
    /// page that is one of the tabs. The largest text needs a row of its own, as Home's does.
    var titleStandsInBar: Bool {
        widePage != nil && !isPushedPage && !dynamicTypeSize.isAccessibilitySize
    }
}

private struct HiddenNavigationTitle: ViewModifier {
    @Environment(\.usesTabletLayout) private var usesTabletLayout

    func body(content: Content) -> some View {
        content
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            // The tablet's tab bar stands where the title would, so anything in the title's place, seen or not, got a
            // second row of its own under the tabs: an empty band above every page.
            .toolbar(removing: usesTabletLayout ? .title : nil)
            .toolbar {
                if !usesTabletLayout {
                    ToolbarItem(placement: .principal) {
                        Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                    }
                }
            }
    }
}

/// A page title that scrolls with its content.
struct BrowseContentTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.largeTitle.bold())
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A root tab's fading title, with a separate wrapping row at accessibility text sizes.
struct RootTabTitle: ViewModifier {
    let title: LocalizedStringKey
    /// The title stays in the bar at every text size: for a page with a search field under its bar, where the row came
    /// below the field, and no buttons that need the title's room.
    var staysInBar = false
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @State private var scroll = RootTabTitleScroll()

    /// What a tablet's bar leaves between the title and the page's margin. The bar starts 10 points into the page at
    /// every size, and the page's content further in.
    private var barInset: CGFloat { widePage.map { max(0, $0.margin - 10) } ?? 0 }
    private var hasOwnRow: Bool { dynamicTypeSize.isAccessibilitySize && !staysInBar }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if hasOwnRow {
                    RootTabTitleText(title: Text(title), isPhoneLandscape: isPhoneLandscape, scroll: scroll)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, pageMargin)
                        .padding(.bottom, 8)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(40, max(0, geometry.contentOffset.y + geometry.contentInsets.top))
            } action: { _, offset in
                scroll.offset = offset
            }
            .toolbar {
                if !hasOwnRow {
                    ToolbarItem(placement: .topBarLeading) {
                        RootTabTitleText(title: Text(title), isPhoneLandscape: isPhoneLandscape, scroll: scroll)
                            // The bar doesn't grow with the text.
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .padding(.leading, barInset)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
    }
}

extension View {
    /// The page's `LibraryPageHeader` in the bar where `titleStandsInBar`: the bar held nothing but the page's buttons,
    /// and the title stood in a row of its own under an empty strip. Set on the page's scroll view.
    func libraryTitleInBar(_ header: LibraryPageHeader) -> some View {
        modifier(LibraryTitleInBar(header: header))
    }
}

private struct LibraryTitleInBar: ViewModifier {
    /// What the tabs take in the middle of the bar while the sidebar is closed, 455 points, with the gap the bar keeps
    /// at both ends. A title a few points too wide for it isn't cut: the bar leaves it out and folds the page's buttons
    /// into a menu.
    private static let tabsWidth: CGFloat = 520

    let header: LibraryPageHeader
    @Environment(\.titleStandsInBar) private var isInBar
    @Environment(\.widePage) private var widePage
    @Environment(PageRoom.self) private var room: PageRoom?
    @State private var scroll = RootTabTitleScroll()

    /// What the tabs leave the title where that is little, as on an upright iPad: the longest is set smaller there, and
    /// the count left out. Nil where both have room.
    private var titleRoom: CGFloat? {
        guard let widePage, room?.sidebarWidth == 0 else { return nil }
        let free = (widePage.width - Self.tabsWidth) / 2 - widePage.margin
        return free < 260 ? max(100, free) : nil
    }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { [isInBar] geometry in
                isInBar ? min(40, max(0, geometry.contentOffset.y + geometry.contentInsets.top)) : 0
            } action: { _, offset in
                scroll.offset = offset
            }
            .toolbar {
                if isInBar {
                    ToolbarItem(placement: .topBarLeading) {
                        let titleRoom = titleRoom
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            RootTabTitleText(
                                title: Text(header.title), isPhoneLandscape: false, scroll: scroll, room: titleRoom)
                            if titleRoom == nil {
                                LibraryPageCount(count: header.count, spokenCount: header.spokenCount)
                                    .fixedSize()
                                    .modifier(FadesWithTitle(scroll: scroll))
                            }
                        }
                        // The bar doesn't grow with the text.
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding(.leading, widePage.map { max(0, $0.margin - 10) } ?? 0)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
    }
}

/// Leaves the bar with the title as the page scrolls.
private struct FadesWithTitle: ViewModifier {
    let scroll: RootTabTitleScroll

    func body(content: Content) -> some View {
        let scrollOffset = scroll.offset
        content
            .opacity(1 - scrollOffset / 40)
            .offset(y: -8 * scrollOffset / 40)
            .accessibilityHidden(scrollOffset >= 40)
    }
}

/// The scroll distance the fading title follows, read only by the title so the tab doesn't redraw.
@MainActor
@Observable
private final class RootTabTitleScroll {
    var offset: CGFloat = 0
}

private struct RootTabTitleText: View {
    let title: Text
    let isPhoneLandscape: Bool
    let scroll: RootTabTitleScroll
    /// The width it may take; a longer title is set smaller. Nil where nothing stands beside it.
    var room: CGFloat?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        title
            .font(isPhoneLandscape ? .title2.bold() : .largeTitle.bold())
            .foregroundStyle(.primary)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(room == nil ? 1 : 0.6)
            // Not only a largest width: the bar then gave the title next to nothing, and it was cut to its dots.
            .frame(width: room, alignment: .leading)
            // Only toolbar titles need their intrinsic width; the separate large-text row wraps.
            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize && room == nil, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .modifier(FadesWithTitle(scroll: scroll))
    }
}

/// The Library's pages that aren't among its chips (`LibrarySection`): rows of the phone's Library page, and of the
/// iPad's sidebar.
enum LibraryListPage: Hashable {
    case genres, favorites

    var title: String {
        switch self {
        case .genres: String(localized: "Genres")
        case .favorites: String(localized: "Favorites")
        }
    }

    var symbol: String {
        switch self {
        case .genres: "guitars"
        case .favorites: "star"
        }
    }
}

struct LibraryListPageView: View {
    let page: LibraryListPage

    var body: some View {
        switch page {
        case .genres: GenresView()
        case .favorites:
            SavedItemsView(songsOnly: true)
                #if DEBUG
            .debugRouteLoaded("favorites")
                #endif
        }
    }
}

/// The page for one value on a browsing stack.
private struct BrowseDestination: View {
    let value: AnyHashable
    @Environment(AccountManager.self) private var accounts

    /// A page belongs to its account, whatever address the server answers at or whether it answers at all: compared
    /// with those too, an open page said "Account changed" when the listener left home or the server went away.
    private func isCurrent(_ accountID: UUID?) -> Bool { accountID == accounts.currentAccountId }

    var body: some View {
        switch value.base {
        case let destination as SearchDetailDestination:
            if isCurrent(destination.source.accountID) {
                Group {
                    switch destination.hit {
                    case .album(let album): AlbumView(summary: album)
                    case .artist(let artist): ArtistView(summary: artist)
                    default: EmptyView()
                    }
                }
                .environment(\.detailSearchOrigin, destination)
            } else {
                ContentUnavailableView(
                    "Account changed", systemImage: "person.crop.circle",
                    description: Text("Return to Search to see this account's results."))
            }
        // A source picked in an album's menu takes the page's place on the path: its own identity starts it over,
        // where the same view with another album kept the first one's songs and never loaded the second's.
        case let album as AlbumSummary: AlbumView(summary: album).id(album.id)
        case let page as AlbumAtService: AlbumView(summary: page.album, opensAtService: true).id(page.album.id)
        case let artist as ArtistSummary: ArtistView(summary: artist)
        case let place as ArtistAtService: ArtistView(summary: place.artist, place: place)
        case let playlist as PlaylistSummary: PlaylistView(summary: playlist)
        case let mix as Mix: MixView(mix: mix)
        case let decade as Decade: DecadeView(decade: decade)
        case let genre as MusicGenre: GenreView(genre: genre)
        case let page as LibraryChipPage: LibraryChipPageView(page: page)
        case let page as LibraryListPage: LibraryListPageView(page: page)
        #if DEBUG
        case is DebugFavoritesPage: SavedItemsView(songsOnly: true).debugRouteLoaded("favorites")
        #endif
        case let page as ArtistAlbumsPage: ArtistAlbumsView(page: page)
        case let page as ArtistSongsPage: ArtistSongsView(page: page)
        case let destination as MadeForYouDestination:
            if isCurrent(destination.source.accountID) {
                MadeForYouView(destination: destination)
            } else {
                ContentUnavailableView(
                    "Account changed", systemImage: "person.crop.circle",
                    description: Text("Return to Home to see this account's mixes."))
            }
        case let destination as JumpBackInDestination:
            if isCurrent(destination.source.accountID) {
                JumpBackInView(destination: destination)
            } else {
                ContentUnavailableView(
                    "Account changed", systemImage: "person.crop.circle",
                    description: Text("Return to Home to see this account's recent listening."))
            }
        case let destination as RecentPlaysDestination:
            if isCurrent(destination.source.accountID) {
                RecentPlaysView(destination: destination)
            } else {
                ContentUnavailableView(
                    "Account changed", systemImage: "person.crop.circle",
                    description: Text("Return to Home to see this account's recent listening."))
            }
        case let destination as AllstarrReleasesDestination:
            if isCurrent(destination.source.accountID),
                AllstarrPresentation.supports(
                    .releases, isAllstarr: accounts.currentServerKind == .allstarr,
                    capabilities: accounts.currentCapabilities
                )
            {
                ForYouReleasesView(releases: destination.releases)
            } else {
                ContentUnavailableView(
                    "Account changed", systemImage: "person.crop.circle",
                    description: Text("Return to Home to see this account's releases."))
            }
        case let destination as ListeningDestination:
            if isCurrent(destination.source.accountID),
                AllstarrPresentation.supports(
                    destination.page.feature, isAllstarr: accounts.currentServerKind == .allstarr,
                    capabilities: accounts.currentCapabilities
                )
            {
                ListeningPageView(page: destination.page)
            } else {
                ContentUnavailableView(
                    "Account changed", systemImage: "person.crop.circle",
                    description: Text("Return to For You to see this account's listening."))
            }
        default:
            ContentUnavailableView("Page unavailable", systemImage: "exclamationmark.triangle")
        }
    }
}

#Preview("Root tab title · Accessibility") {
    NavigationStack {
        ScrollView {
            Text("Your daily mixes")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
        }
        .modifier(RootTabTitle(title: "Made for you"))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Search", systemImage: "magnifyingglass") {}
                Button("Account", systemImage: "person.crop.circle") {}
            }
        }
    }
    .dynamicTypeSize(.accessibility5)
}
