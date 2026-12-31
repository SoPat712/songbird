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
    /// The artist's star; nil where Follow stands in its place.
    var favorite: ArtistFavoriteAction?
    /// The artist the menu at the top pins; nil where artists can't be pinned.
    var pinnable: ArtistSummary?
    let playTopSong: @MainActor (Int) -> Void
    /// Opens the page with everything one of the rows of covers holds.
    let showAll: @MainActor (ArtistShelf) -> Void
    /// Opens the page with all of the artist's songs.
    var showSongs: (@MainActor () -> Void)?
    /// Opens the same page to look for one of them.
    var findSong: (@MainActor () -> Void)?
    let retry: @MainActor @Sendable () async -> Void
    var supportsRadio = true
    /// Allstarr's artist page: singles and EPs apart from the albums, what the artist appears on, similar artists.
    var page: AllstarrArtistPage?
    /// The one service the page is about.
    var place: ArtistAtService?
    /// Opens the artist's page at one of the services, or in the library, by the artist's id there.
    var showService: (@MainActor (AllstarrProvider, String) -> Void)?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.readingContentWidth) private var readingContentWidth
    @Environment(\.locale) private var locale
    @Environment(\.artistFollowAction) private var followAction
    @Environment(\.onPhoneIndex) private var onPhone
    /// The library artist this page's service artist is proven to be, whose links name every place the artist is.
    @State private var tiedLibraryArtist: (page: String, libraryArtistID: String)?
    /// Goes up when the listener says two artists are or aren't the same, so the services are read again.
    @State private var linksRevision = 0
    @State private var barScroll = DetailBarScroll()
    @ScaledMetric(relativeTo: .body) private var releaseTitleSize = 16

    private var artist: ArtistSummary { detail?.summary ?? summary }
    private var name: String { MediaTitleFormatting.artist(artist.name) }
    private var photo: ArtistPhoto {
        ArtistPhoto(
            url: artist.artworkURL, openedFrom: summary.artworkURL,
            // The media server's albums come first: allstarr's page arrives a moment later, and the picture changed
            // with it.
            albumCovers: detail.map {
                ArtistFormatting.photoCovers(of: $0.albums.isEmpty ? page?.albums ?? [] : $0.albums)
            }
                ?? (isLoading ? nil : []))
    }
    /// With songs to play; offline, only when one of the artist's songs is on the phone.
    private var canPlay: Bool {
        !((detail?.topSongs.isEmpty ?? true) && (detail?.albums.isEmpty ?? true))
            && !(onPhone.map { !$0.holds(artist: artist) } ?? false)
    }

    var body: some View {
        pageContent
            .environment(\.hasHeaderAcross, true)
            .detailBar(
                DetailBar(
                    title: name, shape: .round, covers: photo.groundCovers, openedFrom: summary.artworkURL,
                    canPlay: canPlay && !isPreparingPlayback,
                    isPlaying: { [id = artist.id] in $0.kind == .artist && $0.id == id },
                    play: { _, shuffled in play(shuffled) }
                ) { ArtistPhotoView(photo: photo) }, scroll: barScroll
            ) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        findSong?()
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .tint(nil)
                    .disabled(detail == nil || findSong == nil)
                    .accessibilityLabel("Find a song by \(name)")
                }
                if let pinnable { ToolbarItem(placement: .topBarTrailing) { ArtistPinMenu(artist: pinnable) } }
            }
    }

    private var pageContent: some View {
        ScrollView {
            VStack(spacing: 0) {
                header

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
        // On a phone's side the header's colors go out to the screen's edges.
        .scrollClipDisabled(isPhoneLandscape)
        .followsDetailCover(.round, scroll: barScroll)
    }

    private var header: some View {
        ArtistHeader(name: name, photo: photo, facts: subtitle, isLoadingFacts: detail == nil && isLoading) {
            DetailButtons(
                title: name, canPlay: canPlay, isPreparing: isPreparingPlayback,
                play: { _, shuffled in play(shuffled) }
            ) { ownButtons }
        } services: {
            DetailServicesRow(
                itemID: artist.id, kind: .artist,
                tiedLibraryArtistID: tiedLibraryArtist?.page == artist.id
                    ? tiedLibraryArtist?.libraryArtistID : nil,
                linksRevision: linksRevision, only: place?.provider, services: page?.services ?? [],
                open: showService)
        }
    }

    @ViewBuilder private var ownButtons: some View {
        if supportsRadio {
            Button(action: radio) {
                DetailButtonLabel(
                    text: String(localized: "Radio"), systemImage: "dot.radiowaves.left.and.right")
            }
            .detailButton()
            .accessibilityLabel("Start \(name) radio")
        }
        if let followAction {
            ArtistFollowButton(action: followAction)
        } else if let favorite {
            ArtistFavoriteButton(action: favorite)
        }
    }

    private var subtitle: String {
        var shownAlbums: Int?
        if let detail, let page, page.complete { shownAlbums = Self.shownAlbums(detail, page: page).count }
        return ArtistFormatting.subtitle(
            summary: artist, detail: detail, shownAlbums: shownAlbums, showsPlays: factsStore?.countsPlays != true)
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
