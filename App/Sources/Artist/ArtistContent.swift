import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

struct ArtistContent: View {
    let summary: ArtistSummary
    let detail: ArtistDetail?
    let latestReleaseDetail: AlbumDetail?
    let isLoading: Bool
    let hasError: Bool
    /// The page is drawn from what the phone kept of the artist; with nothing kept, its rows are empty placeholders.
    var isOffline = false
    /// The failure was the artist's streaming service not answering.
    var serviceDidNotAnswer = false
    let isPreparingPlayback: Bool
    /// Plays the artist's songs, shuffled when the argument is true.
    let play: @MainActor (Bool) -> Void
    let radio: @MainActor () -> Void
    let playTopSong: @MainActor (Int) -> Void
    /// Opens the page with everything one of the rows of covers holds.
    let showAll: @MainActor (ArtistShelf) -> Void
    /// Opens the page with all of the artist's songs.
    var showSongs: (@MainActor () -> Void)?
    let retry: @MainActor @Sendable () async -> Void
    var supportsRadio = true
    /// Allstarr's artist page: singles and EPs apart from the albums, what the artist appears on, similar artists.
    var page: AllstarrArtistPage?
    /// The one service the page is about.
    var place: ArtistAtService?
    /// Opens the artist's page at one of the services, or in the library, by the artist's id there.
    var showService: (@MainActor (AllstarrProvider, String) -> Void)?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.readingContentWidth) private var readingContentWidth
    @Environment(\.locale) private var locale
    @Environment(\.artistFollowAction) private var followAction
    @Environment(\.onPhoneIndex) private var onPhone
    @State private var palette: ArtworkPalette?
    /// The library artist this page's service artist is proven to be, whose links name every place the artist is.
    @State private var tiedLibraryArtist: (page: String, libraryArtistID: String)?
    /// Goes up when the listener says two artists are or aren't the same, so the services are read again.
    @State private var linksRevision = 0
    /// The status bar and Dynamic Island's height, which the header's photo starts below.
    @State private var topInset: CGFloat = 0
    /// Whether the header's photo is still behind the status bar, where the system's haze stays off it.
    @State private var photoIsUnderStatusBar = true
    /// What the phone's top buttons stand on.
    @State private var headerUnderBar = HeaderUnderBar.picture(eighth: 1)
    @State private var headerSize = CGSize.zero
    /// The topmost head in the header's photo. The photo runs to the very top with its top edge kept,
    /// which put a head at the top of a photo under the Dynamic Island. So now
    /// the header keeps the same space on every artist, and where the phone finds a face the photo moves down
    /// within it until the hair and everything below is in frame.
    @State private var face: ArtworkFace?
    /// The screen's own top inset: the status bar with the Dynamic Island, without the bar of buttons under it
    /// that `topInset` includes.
    @State private var islandInset: CGFloat = 0

    @ScaledMetric(relativeTo: .largeTitle) private var nameSize = 36
    @ScaledMetric(relativeTo: .body) private var releaseTitleSize = 16

    private var artist: ArtistSummary { detail?.summary ?? summary }
    /// The photo's colors, or at first those of the tile the page was opened from: a service's artist has another
    /// address for the photo in Search than on the page, which then opened without a picture or a color.
    private var headerPalette: ArtworkPalette? {
        guard contrast != .increased else { return nil }
        return palette ?? ArtworkPalette.known(for: artist.artworkURL)
            ?? ArtworkPalette.known(for: summary.artworkURL)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if isPhoneLandscape {
                    PhoneLandscapeHeader {
                        ArtworkImage(
                            url: artist.artworkURL, openedFrom: summary.artworkURL,
                            cornerRadius: SongbirdRadius.cover, placeholder: .person)
                    } information: {
                        VStack(alignment: .leading, spacing: 14) {
                            artistInformation
                            actions
                        }
                    }
                } else {
                    header
                    actions
                        .padding(.horizontal, pageMargin)
                        .padding(.top, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                DetailServicesRow(
                    itemID: artist.id, kind: .artist,
                    tiedLibraryArtistID: tiedLibraryArtist?.page == artist.id
                        ? tiedLibraryArtist?.libraryArtistID : nil,
                    linksRevision: linksRevision, only: place?.provider, services: page?.services ?? [],
                    open: showService
                )
                .foregroundStyle(.secondary)
                // As far under the buttons as the buttons are under the photo.
                .padding(.top, widePage == nil ? 0 : 6)
                .padding(.horizontal, pageMargin)
                .frame(maxWidth: readingContentWidth, alignment: .leading)

                if place == nil {
                    ArtistCouldBeSection(
                        artist: artist,
                        detail: detail,
                        tied: { [page = artist.id] id in tiedLibraryArtist = id.map { (page, $0) } },
                        answered: { linksRevision += 1 }
                    )
                    .padding(.horizontal, pageMargin)
                    .frame(maxWidth: readingContentWidth, alignment: .leading)
                }

                PlaceholderReveal(isPlaceholder: detail == nil && isLoading) {
                    if let detail {
                        if let release = detail.latestRelease {
                            latestRelease(release)
                                .frame(maxWidth: latestReleaseWidth)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, pageMargin)
                                .padding(.top, 16)
                                .frame(maxWidth: readingContentWidth)
                                .revealSlot(0)
                        }
                        if !detail.topSongs.isEmpty {
                            topSongs(detail)
                                .padding(.top, 16)
                                .frame(maxWidth: readingContentWidth)
                        }
                        if !Self.shownAlbums(detail, page: page).isEmpty {
                            albums(detail)
                                .padding(.top, 16)
                                .phoneLandscapeReadingWidth()
                                .revealSlot(7)
                        }
                        if let page, page.hasShelves {
                            ArtistPageShelves(page: page, showAll: showAll)
                                .padding(.top, 16)
                                .phoneLandscapeReadingWidth()
                                .transition(.opacity)
                        }
                        if detail.latestRelease == nil, detail.topSongs.isEmpty, detail.albums.isEmpty, !isLoading,
                            page?.hasShelves != true
                        {
                            // A page with nothing on it is a dead end: a song's artist can be one the server
                            // has no music for. It offers the search that finds the artist under the same name.
                            VStack(spacing: 4) {
                                Text("Nothing here for this artist")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Button {
                                    SearchHandoff.shared.open(artist.name)
                                } label: {
                                    Text("Search for \(artist.name)")
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(.rect)
                                }
                                .tint(SongbirdColor.accent)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(20)
                            .revealSlot(0)
                        }
                    } else if hasError, isOffline {
                        SavedPagePlaceholder(count: 5, artworkSize: 40, artworkCornerRadius: 5)
                            .padding(.horizontal, pageMargin)
                            .padding(.top, 16)
                            .frame(maxWidth: readingContentWidth)
                            .revealSlot(0)
                    } else if hasError {
                        InlineLoadError(
                            message: serviceDidNotAnswer
                                ? DetailServicesRow.didNotAnswer(itemID: artist.id, kind: .artist)
                                : String(localized: "Couldn't load artist"),
                            spokenRetryLabel: String(localized: "Try loading artist again"), retry: retry
                        )
                        .padding(20)
                        .revealSlot(0)
                    }
                } placeholder: {
                    loadingPlaceholder
                }
            }
            .padding(.bottom, 20)
        }
        .scrollBarBelowTopBar(isPhoneLandscape ? 0 : topInset)
        .ignoresSafeArea(edges: isPhoneLandscape ? [] : .top)
        // No system haze over the photo, as on playlist pages: it blurs a head at the top of the photo.
        // The haze returns once the page has scrolled past the photo.
        .scrollEdgeEffectHidden(photoIsUnderStatusBar && !isPhoneLandscape, for: .top)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top < 240
        } action: { _, isUnder in
            // A wide page's buttons change from the photo's colors to the page's with it.
            withAnimation(widePage == nil || reduceMotion ? nil : SongbirdMotion.quick) {
                photoIsUnderStatusBar = isUnder
            }
        }
        .onScrollGeometryChange(for: HeaderUnderBar.self) {
            [
                isPhonePage = widePage == nil && !isPhoneLandscape, topInset, headerSize,
                slide = photoSlide(in: headerSize), photoHeight = photoHeight(in: headerSize)
            ] geometry in
            guard isPhonePage, headerSize.height > 0 else { return .picture(eighth: 1) }
            return HeaderUnderBar(
                scrolled: geometry.contentOffset.y + geometry.contentInsets.top, topInset: topInset,
                height: headerSize.height, pictureEnds: 0.75, pictureTop: slide, pictureHeight: photoHeight)
        } action: { _, part in
            withAnimation(reduceMotion ? nil : SongbirdMotion.quick) { headerUnderBar = part }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.safeAreaInsets.top
        } action: { inset in
            topInset = inset
            let window = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first
            islandInset = min(inset, window?.safeAreaInsets.top ?? inset)
        }
        .task(id: artist.artworkURL) {
            // A photo looked at before is framed from the start; a new one settles once it has been looked at.
            if let known = ArtworkFace.known(for: artist.artworkURL) {
                face = known
                return
            }
            face = nil
            let found = await ArtworkFace.load(from: artist.artworkURL)
            guard !Task.isCancelled else { return }
            face = found
        }
        .background(Color(.systemBackground))
        .navigationTitle(MediaTitleFormatting.artist(artist.name))
        .hiddenNavigationTitle()
        .toolbarColorScheme(navigationColorScheme, for: .navigationBar)
        .task(id: contrast == .increased ? nil : artist.artworkURL) {
            palette = nil
            guard contrast != .increased else { return }
            let loaded = await ArtworkPalette.load(from: artist.artworkURL)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                palette = loaded
            }
        }
    }

    private var navigationColorScheme: ColorScheme? {
        guard !isPhoneLandscape, let headerPalette else { return nil }
        // Past the photo the status bar and the buttons stand on the page, where white ones can't be read.
        guard widePage == nil else { return photoIsUnderStatusBar ? (headerPalette.isDark ? .dark : .light) : nil }
        return switch headerUnderBar {
        case .picture(let eighth): headerPalette.isDark(inEighth: eighth) ? .dark : .light
        case .foot: headerPalette.isDark ? .dark : .light
        case .page: nil
        }
    }

    /// The header without the status bar: on a wide page that lies on its side, a smaller part of what little height
    /// it has.
    private var headerHeight: CGFloat {
        widePage.map { min(300, max(220, $0.height * 0.28)) } ?? 300
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 120)
            Text(MediaTitleFormatting.artist(artist.name))
                .font(.system(size: nameSize, weight: .heavy))
                .foregroundStyle(headerPalette?.primaryText ?? .primary)
                .accessibilityAddTraits(.isHeader)
            if !subtitle.isEmpty {
                Text(subtitle.breakingAfterDots)
                    .font(.footnote)
                    .foregroundStyle(headerPalette?.secondaryText ?? .secondary)
                    .transition(.opacity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        // The name settles upward as the artist's counts arrive beneath it.
        .animation(reduceMotion ? nil : SongbirdMotion.large, value: detail == nil)
        .padding(.horizontal, pageMargin)
        .padding(.bottom, 16)
        // The photo keeps its height below the status bar band.
        .frame(maxWidth: .infinity, minHeight: headerHeight + topInset, alignment: .bottomLeading)
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            headerSize = $0
        }
        .background {
            GeometryReader { geometry in
                Group {
                    if widePage == nil { photo(in: geometry.size) } else { widePhoto(in: geometry.size) }
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func photo(in size: CGSize) -> some View {
        // The sharp portrait runs to the very top. A flat band of its color above it read as a broken strip,
        // worst in the player's sheet. Top alignment protects the head when a tall source
        // photo needs cropping; a short shade keeps the status bar and the buttons over it legible.
        let slide = photoSlide(in: size)
        return ZStack(alignment: .top) {
            headerPalette?.background ?? Color(.systemBackground)
            if slide > 0 {
                // What the slide opens above the photo is the photo's own top, blurred, so the picture
                // seems to go on: a flat band of its color there read as a broken strip.
                ArtworkImage(
                    url: artist.artworkURL, openedFrom: summary.artworkURL, cornerRadius: 0, placeholder: .person,
                    alignment: .top
                )
                .frame(width: size.width, height: size.height)
                .scaleEffect(1.15, anchor: .top)
                .blur(radius: 26, opaque: true)
            }
            ArtworkImage(
                url: artist.artworkURL, openedFrom: summary.artworkURL, cornerRadius: 0, placeholder: .person,
                alignment: .top
            )
            .frame(width: size.width, height: size.height)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [slide > 0 ? .clear : .black, .black], startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 40)
                    Color.black
                }
            }
            .offset(y: slide)
            LinearGradient(
                colors: [(headerPalette?.isDark(inEighth: 1) == false ? Color.white : .black).opacity(0.35), .clear],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: topInset + 28)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipped()
        .animation(reduceMotion ? nil : SongbirdMotion.large, value: slide)
        .overlay {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.45),
                    .init(color: headerPalette?.background ?? Color(.systemBackground), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// A wide page has the photo whole at its right end, fading into its own color toward the name. Stretched across
    /// the page a portrait showed little more than a forehead.
    private func widePhoto(in size: CGSize) -> some View {
        ZStack(alignment: .topTrailing) {
            headerPalette?.background ?? Color(.systemBackground)
            ArtworkImage(
                url: artist.artworkURL, openedFrom: summary.artworkURL, cornerRadius: 0, placeholder: .person,
                alignment: .top
            )
            .frame(width: min(size.width * 0.62, size.height * 1.2), height: size.height)
            .mask {
                LinearGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.5)],
                    startPoint: .leading, endPoint: .trailing)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    /// How far the header's photo starts below the screen's top edge: as far as the head needs to clear the
    /// island, and never further than the island reaches.
    private func photoSlide(in size: CGSize) -> CGFloat {
        guard let face, face.aspect > 0 else { return 0 }
        return min(max(0, islandInset - face.top * photoHeight(in: size)), islandInset)
    }

    /// The photo fills the header from its top edge, so how high it is drawn follows from its shape.
    private func photoHeight(in size: CGSize) -> CGFloat {
        guard let face, face.aspect > 0 else { return size.height }
        return max(size.height, size.width / face.aspect)
    }

    private var subtitle: String {
        var shownAlbums: Int?
        if let detail, let page, page.complete { shownAlbums = Self.shownAlbums(detail, page: page).count }
        return ArtistFormatting.subtitle(
            summary: artist, detail: detail, shownAlbums: shownAlbums, showsPlays: factsStore?.countsPlays != true)
    }

    private var artistInformation: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(MediaTitleFormatting.artist(artist.name))
                .font(.largeTitle.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
            if !subtitle.isEmpty {
                Text(subtitle.breakingAfterDots)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var actions: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: actionsShareARow ? 12 : 10))
        // With songs to play; offline, only when one of the artist's songs is on the phone.
        let canPlay =
            !((detail?.topSongs.isEmpty ?? true) && (detail?.albums.isEmpty ?? true))
            && !(onPhone.map { !$0.holds(artist: artist) } ?? false)
        let rows =
            actionsShareARow
            ? AnyLayout(HStackLayout(spacing: 12))
            : AnyLayout(VStackLayout(spacing: 10))
        return rows {
            // The pair every page about one thing has.
            PlaylistPlaybackButtons(
                title: MediaTitleFormatting.artist(artist.name), canPlay: canPlay, isPreparing: isPreparingPlayback,
                play: { _, shuffled in play(shuffled) }
            )
            .frame(maxWidth: actionsShareARow ? 340 : nil)
            if supportsRadio || followAction != nil {
                layout { secondaryActions }
            }
        }
    }

    /// A wide page has the room for all four buttons beside each other.
    private var actionsShareARow: Bool { widePage != nil && !dynamicTypeSize.isAccessibilitySize }
    /// As high as Play and Shuffle where they stand beside them.
    private var secondaryActionHeight: CGFloat { actionsShareARow ? 48 : 44 }

    @ViewBuilder
    private var secondaryActions: some View {
        if supportsRadio {
            Button(action: radio) {
                Text("Radio")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SongbirdColor.accent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: actionsShareARow ? nil : .infinity, minHeight: secondaryActionHeight)
                    .background(Color(.secondarySystemBackground), in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start \(MediaTitleFormatting.artist(artist.name)) radio")
        }

        if let followAction {
            ArtistFollowButton(action: followAction, minHeight: secondaryActionHeight)
        }
    }

    /// As wide as one of the columns the top songs under it stand in; across the whole page its arrow was far from it.
    private var latestReleaseWidth: CGFloat {
        guard let widePage else { return .infinity }
        let columns = WidePage.songColumns(
            in: widePage.contentWidth, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        return columns > 1 ? widePage.halfWidth : .infinity
    }

    private func latestRelease(_ release: AlbumSummary) -> some View {
        let releaseDetail = latestReleaseDetail?.id == release.id ? latestReleaseDetail : nil
        let metadata =
            releaseDetail.map {
                String(AttributedString(localized: "Album · ^[\($0.songCount) song](inflect: true)").characters)
            } ?? String(localized: "Album")
        return NavigationLink(value: release.page(atService: place != nil)) {
            HStack(spacing: 12) {
                ArtworkImage(url: release.artworkURL, cornerRadius: SongbirdRadius.coverRow, placeholder: .album)
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(ArtistFormatting.releaseHeading(release, detail: releaseDetail, locale: locale))
                        .font(.caption2.bold())
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Text(MediaTitleFormatting.album(release.title))
                        .font(.system(size: releaseTitleSize, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(metadata)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                RowChevron()
            }
            .frame(minHeight: 64)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            "\(ArtistFormatting.releaseHeading(release, detail: releaseDetail, locale: locale)), \(MediaTitleFormatting.album(release.title)), \(metadata)"
        )
        .accessibilityHint("Open album")
        .prefetchExternalAlbum(id: release.id)
        .offlineDimmed(
            onPhone.map { !$0.holds(album: release) } ?? false, opening: release.page(atService: place != nil))
    }

    /// The latest release, the top songs heading and five songs, where the artist's own will land.
    private var loadingPlaceholder: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShimmerSkeletonRow(artworkSize: 64, verticalPadding: 0)
                .padding(.horizontal, pageMargin)
                .padding(.top, 16)
                .revealSlot(0)
            Text("Top songs")
                .font(.title3.bold())
                .hidden()
                .overlay(alignment: .leading) { ShimmerSkeletonBar(width: 110, height: 18) }
                .padding(.horizontal, pageMargin)
                .padding(.top, 16)
                .padding(.bottom, 2)
                .revealSlot(1)
            SongColumns(items: Array(0..<topSongLimit), id: \.self, isLazy: false) { index, _ in
                ShimmerSkeletonRow(index: index, minHeight: 60)
                    .revealSlot(index + 2)
            }
        }
        .frame(maxWidth: readingContentWidth)
        .shimmering()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading artist")
    }

    private func topSongs(_ detail: ArtistDetail) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionHeading(title: String(localized: "Top songs"), size: .detail, opens: showSongs)
                .padding(.horizontal, pageMargin)
                .revealSlot(1)
            // The list has the margin and not the row, so a selecting row's check circle starts at the margin and not
            // at the screen's edge.
            SongColumns(items: Array(detail.topSongs.prefix(topSongLimit)), isLazy: false) { index, song in
                ArtistSongRow(
                    song: song,
                    number: index + 1,
                    albumLine: ArtistFormatting.albumLine(for: song, detail: detail)
                ) {
                    playTopSong(index)
                }
                .modifier(LovedSongMark(song: song, gutterWidth: pageMargin))
                .songContextMenu(song, swipeGutter: pageMargin)
                // The height its words need. The page offered each row about 60 points, and a title or album
                // line that wrapped ran over the divider below it, further still beside a check circle.
                .fixedSize(horizontal: false, vertical: true)
                .revealSlot(index + 2)
            }
        }
    }

    /// Two columns of three on a wide page.
    private var topSongLimit: Int { widePage == nil ? 5 : 6 }

    /// With allstarr's page, Albums holds only albums (the page's own list, services' included); singles, EPs and
    /// releases led by others move to their own shelves. Without it, the media server's list as it is.
    static func shownAlbums(_ detail: ArtistDetail, page: AllstarrArtistPage?) -> [AlbumSummary] {
        guard let page else { return detail.albums }
        if !page.albums.isEmpty { return page.albums }
        let elsewhere = Set((page.singles + page.appearsOn).map(\.id))
        return detail.albums.filter { !elsewhere.contains($0.id) }
    }

    private func albums(_ detail: ArtistDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // The name opens every album and carries the arrow, as a section does on Home and For You.
            SectionHeading(title: ArtistShelf.albums.title, size: .detail) { showAll(.albums) }
                .padding(.horizontal, pageMargin)

            if let widePage {
                // The columns of the page the heading opens, and two rows of them: with all of an artist's albums here
                // the shelves under them were several screens away.
                let columns = CoverLayout.large.columns(
                    width: widePage.contentWidth, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
                LazyVGrid(columns: columns, alignment: .leading, spacing: AlbumGrid.rowSpacing) {
                    ForEach(Self.shownAlbums(detail, page: page).prefix(max(4, columns.count * 2))) { album in
                        NavigationLink(value: album.page(atService: place != nil)) { AlbumTile(album: album) }
                            .buttonStyle(.plain)
                            .albumContextMenu(album)
                            .accessibilityLabel(
                                "\(MediaTitleFormatting.album(album.title)), \(AlbumFormatting.artistAndYear(album))"
                            )
                            .prefetchExternalAlbum(id: album.id)
                            .offlineDimmed(
                                onPhone.map { !$0.holds(album: album) } ?? false,
                                opening: album.page(atService: place != nil))
                    }
                }
                .padding(.horizontal, pageMargin)
            } else {
                ScrollView(.horizontal) {
                    ShelfStack(spacing: 12) {
                        ForEach(Self.shownAlbums(detail, page: page)) { album in
                            NavigationLink(value: album.page(atService: place != nil)) {
                                // Title and year under the cover, as on a tablet and on every other shelf.
                                AlbumShelfTile(
                                    title: MediaTitleFormatting.album(album.title),
                                    caption: album.year.map { String($0) } ?? ""
                                ) {
                                    ArtworkImage(
                                        url: album.artworkURL, item: album.id, cornerRadius: SongbirdRadius.cover,
                                        placeholder: .album)
                                }
                            }
                            .buttonStyle(.plain)
                            .albumContextMenu(album)
                            .accessibilityLabel(
                                "\(MediaTitleFormatting.album(album.title)), \(AlbumFormatting.artistAndYear(album))"
                            )
                            .prefetchExternalAlbum(id: album.id)
                            .offlineDimmed(
                                onPhone.map { !$0.holds(album: album) } ?? false,
                                opening: album.page(atService: place != nil))
                        }
                    }
                    .padding(.horizontal, pageMargin)
                }
                .scrollIndicators(.hidden)
                .shelfHeight()
            }
        }
    }

}

/// A song on an artist's page: its album takes the artist's place under the title.
struct ArtistSongRow: View {
    let song: LibraryTrack
    /// Its place among the top songs, nil in a list of all of them.
    let number: Int?
    let albumLine: String?
    let play: @MainActor () -> Void
    @Environment(\.usesTabletLayout) private var usesTabletLayout

    var body: some View {
        HStack(spacing: 0) {
            button
            SongRowMoreButton(song: song)
                .songRowEnd()
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)
                .padding(.leading, 56)
                .songRowEnd()
        }
    }

    private var button: some View {
        Button(action: play) {
            SongRowLabel(song: song, subtitle: albumLine ?? "")
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            [
                number.map {
                    String(
                        localized: "Top song \($0.formatted(.number.grouping(.never)))",
                        comment: "Position in the artist’s top songs.")
                }, MediaTitleFormatting.song(song.track.title),
                song.isExplicit == true ? String(localized: "Explicit") : nil, albumLine,
                AlbumFormatting.trackDuration(song.track.duration),
            ]
            .compactMap { $0 }.joined(separator: ", ")
        )
        .saysWhilePlaying(song.track)
        .accessibilityHint(number == nil ? "Play this song" : "Play this song from the artist's top songs")
    }
}
