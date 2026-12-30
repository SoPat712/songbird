import DesignSystem
import Foundation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct OnDeviceView: View {
    var showsNavigationTitle = true
    var offlineRetry: (@MainActor () -> Void)? = nil
    var offlineIsRetrying = false
    @Environment(\.pageMargin) private var pageMargin
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(\.isPadDevice) private var isPadDevice
    @State private var downloads = DownloadManager.shared
    @State private var cachedSongs = CachedSongsIndex.shared
    @State private var isReady = false

    var body: some View {
        let accountId = accounts.currentAccountId
        let downloaded = downloads.accountId == accountId ? downloads.downloadedItems : []
        // Songs kept from listening play offline too, so they're listed beside downloads.
        let cached = cachedSongs.accountId == accountId ? cachedSongs.songs : []

        let content = OnDeviceContent(
            accountId: accountId,
            items: downloaded,
            kept: OnDeviceLibrary.items(for: cached, excluding: downloaded),
            itemsRevision: downloads.downloadedItemsRevision,
            cachedIDs: cached.map(\.track.id),
            isReady: isReady && downloads.accountId == accountId,
            currentTrackId: player.currentTrack?.id,
            isPlaying: player.isPlaying,
            play: { tracks, selectedId, shuffle in
                guard let accountId,
                    accounts.currentAccountId == accountId,
                    downloads.accountId == accountId
                else { return }
                let playable = tracks.filter { downloads.isDownloaded($0.id) || cachedSongs.contains($0.id) }
                guard !playable.isEmpty else { return }
                let index = selectedId.flatMap { id in playable.firstIndex { $0.id == id } }
                guard selectedId == nil || index != nil else { return }
                player.play(
                    playable,
                    startingAt: index,
                    context: QueueContext(kind: .songs, title: ThisDevice.onThis),
                    shuffle: shuffle
                )
            },
            rowContent: { row in
                // The star first and its margin named, so it slides with the row inside the swiped card.
                row
                    .modifier(LovedSongMark(song: LibraryTrack(track: row.track), gutterWidth: pageMargin))
                    .songContextMenu(
                        LibraryTrack(track: row.track), showsDownloadStatus: false, loadsFavorite: true,
                        swipeGutter: pageMargin
                    )
            },
            offlineRetry: offlineRetry,
            offlineIsRetrying: offlineIsRetrying
        )

        Group {
            if showsNavigationTitle {
                content
                    .navigationTitle(
                        isPadDevice ? String(localized: "On this iPad") : String(localized: "On this iPhone")
                    )
                    .hiddenNavigationTitle()
            } else {
                content
            }
        }
        .task(id: accountId) {
            isReady = false
            async let cachedActivation: Void = cachedSongs.activate(accountId: accountId)
            await downloads.activate(accountId: accountId, musicConnection: accounts.currentMusicConnection)
            await cachedActivation
            if !Task.isCancelled { isReady = true }
        }
    }
}

private struct OnDeviceContent<Row: View>: View {
    let accountId: UUID?
    let items: [DownloadItem]
    /// The songs kept from listening, most recently played first.
    var kept: [DownloadItem] = []
    let itemsRevision: UUID
    let cachedIDs: [String]
    let isReady: Bool
    let currentTrackId: String?
    let isPlaying: Bool
    let play: @MainActor ([PlayableTrack], String?, Bool) -> Void
    let rowContent: (OnDeviceSongRow) -> Row
    var offlineRetry: (@MainActor () -> Void)? = nil
    var offlineIsRetrying = false
    @State private var sort = OnDeviceSort.title
    @State private var library = OnDeviceLibrary()
    @State private var presentedAccountId: UUID?
    @State private var presentedSort: OnDeviceSort?
    @State private var indexMark = LetterIndexMark()
    @State private var coasting = CoastingList()
    @State private var indexInset = LetterIndexInset()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.widePage) private var widePage
    @Environment(\.titleStandsInBar) private var titleStandsInBar
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    /// A list shorter than about two screens is all in view; the A–Z slider would only be in its way.
    static var indexMinimum: Int { 30 }

    var body: some View {
        let albums = presentedAccountId == accountId ? library.albums : []
        let tracks = presentedAccountId == accountId ? library.tracks : []
        let letterStarts = presentedAccountId == accountId ? library.letterStarts : [:]
        // The A–Z slider of Songs and Artists, for the list by title (the phone holds the whole list, so every
        // letter's place is known and the empty ones are faded).
        let showsIndex =
            sort == .title && presentedSort == .title && tracks.count >= Self.indexMinimum
            && !dynamicTypeSize.isAccessibilitySize
        // The letters at the edge need 32 points.
        let rowInsets = EdgeInsets(
            top: 0, leading: pageMargin, bottom: 0, trailing: showsIndex ? max(32, pageMargin) : pageMargin)

        let header = LibraryPageHeader(
            title: isPadDevice ? String(localized: "On this iPad") : String(localized: "On this iPhone"),
            count: isReady && presentedAccountId == accountId ? tracks.count : nil,
            spokenCount: HomeFormatting.songCount(tracks.count), isBesideLetters: showsIndex)
        let headerHeight = LibraryPageHeader.height(titleStandsInBar: titleStandsInBar)

        GeometryReader { page in
            // SwiftUI measures on the main thread; the proxy only isn't marked for it.
            nonisolated(unsafe) let geometry = page
            ScrollViewReader { proxy in
                List {
                    header.standsIn(coasting).onGeometryChange(for: CGFloat.self) { header in
                        max(headerHeight, header.frame(in: .global).maxY - geometry.frame(in: .global).minY)
                    } action: {
                        indexInset.top = $0
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                    if isPhoneLandscape, let offlineRetry {
                        OfflineBanner(
                            songCount: presentedAccountId == accountId ? tracks.count : items.count + kept.count,
                            isRetrying: offlineIsRetrying, retry: offlineRetry
                        )
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 18, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }

                    if albums.isEmpty, isReady, presentedAccountId == accountId {
                        ContentUnavailableView(
                            "No downloads yet",
                            systemImage: "arrow.down.circle.fill",
                            description: Text("Download an album or playlist from its ••• menu to listen offline.")
                        )
                        // In the middle of the page, as on Songs, Artists and Albums.
                        .fillsLibraryPage(height: geometry.size.height)
                        .listRowInsets(EdgeInsets(top: 0, leading: pageMargin, bottom: 0, trailing: pageMargin))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }

                    ForEach(albums) { album in
                        Section {
                            ForEach(album.items) { item in
                                // One view per song by its type alone, so the list needn't build every row to count
                                // them each time the page updates (see the playlist page's rows).
                                ZStack {
                                    rowContent(
                                        OnDeviceSongRow(
                                            track: item.track,
                                            namesAlbum: !album.showsHeader,
                                            keepsMarkRoom: library.holdsStreamedSongs,
                                            isCurrent: currentTrackId == item.id,
                                            isPlaying: isPlaying,
                                            play: { play(tracks, item.id, false) }
                                        ))
                                }
                                .listRowInsets(rowInsets)
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                            }
                        } header: {
                            if let letter = album.letter {
                                // The Songs page's letter headings, for the same list on the phone.
                                Text(letter)
                                    .font(.footnote.bold())
                                    .foregroundStyle(.secondary)
                                    .textCase(nil)
                                    .tellsLetterIndex(
                                        indexMark, letter: letter, top: { geometry.frame(in: .global).minY },
                                        order: { library.albums.compactMap(\.letter) }
                                    )
                                    .accessibilityAddTraits(.isHeader)
                                    // As close to its songs as a letter is on the Songs page, not a list's roomy header.
                                    .listRowInsets(
                                        EdgeInsets(top: 6, leading: pageMargin, bottom: 2, trailing: pageMargin))
                            } else if album.showsHeader {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    if !album.artist.isEmpty {
                                        Text(album.artist)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                .textCase(nil)
                                // The list's own inset for a header isn't a wide page's margin.
                                .listRowInsets(
                                    widePage.map {
                                        EdgeInsets(top: 12, leading: $0.margin, bottom: 6, trailing: $0.margin)
                                    }
                                )
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .phoneLandscapeReadingWidth()
                .frame(maxWidth: .infinity)
                .listRowSpacing(0)
                .listSectionSpacing(0)
                .environment(\.defaultMinListRowHeight, 0)
                .environment(\.defaultMinListHeaderHeight, 0)
                .environment(\.songRowsAreBesideLetters, showsIndex)
                .scrollContentBackground(.hidden)
                .background(Color(.systemBackground))
                .tint(SongbirdColor.accent)
                .libraryTitleInBar(header)
                .toolbar {
                    // Sort and Shuffle in the top bar's pill, as on Songs and Albums, so every list page has the same
                    // top: the page's own large Play and Shuffle buttons are gone. A song's row plays from there.
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        LibrarySortMenu("Sort downloaded songs", currentChoice: sort.title) {
                            Picker("Sort downloaded songs", selection: $sort) {
                                ForEach(OnDeviceSort.allCases, id: \.self) { sort in
                                    Text(sort.title).tag(sort)
                                }
                            }
                        }
                        Button {
                            play(tracks, nil, true)
                        } label: {
                            Image(systemName: "shuffle")
                                .accessibilityHidden(true)
                        }
                        .disabled(tracks.isEmpty)
                        .accessibilityLabel("Shuffle downloaded songs")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if showsIndex {
                        LetterIndexPlacement(inset: indexInset, availableHeight: geometry.size.height) { height in
                            LetterIndexBar(
                                height: height, mark: indexMark, inset: indexInset, available: Set(letterStarts.keys),
                                select: { letter, glides in
                                    jump(
                                        to: letter, starts: letterStarts, first: tracks.first?.id, proxy: proxy,
                                        animated: glides)
                                },
                                step: { offset in
                                    let held = LetterIndexNavigation.letters.filter { letterStarts[$0] != nil }
                                    guard !held.isEmpty else { return }
                                    let current = held.firstIndex(of: indexMark.letter) ?? 0
                                    jump(
                                        to: held[min(held.count - 1, max(0, current + offset))], starts: letterStarts,
                                        first: tracks.first?.id, proxy: proxy
                                    )
                                }
                            )
                        }
                        .phoneLandscapeReadingWidth(alignment: .trailing)
                        .frame(maxWidth: .infinity)
                    }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting { indexMark.scrolledByHand() }
                }
                .onChange(of: sort) { indexMark.start(at: "A") }
            }
        }
        .task(
            id: OnDeviceLayoutID(
                accountId: accountId, itemsRevision: itemsRevision, cachedIDs: cachedIDs, sort: sort, isReady: isReady)
        ) {
            guard isReady else { return }
            let accountId = accountId
            let items = items
            let kept = kept
            let sort = sort
            let task = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return OnDeviceLibrary() }
                return OnDeviceLibrary(downloads: items, kept: kept, sort: sort)
            }
            let updated = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled else { return }
            // Finished and removed downloads slide in and out; a first look or a new sort just appears.
            let animates = !reduceMotion && presentedAccountId == accountId && presentedSort == sort
            withAnimation(animates ? SongbirdMotion.list : nil) {
                library = updated
            }
            // A first look or a new order starts the slider at the list's first letter (numbers file under "#").
            if !animates, let first = updated.albums.first?.letter { indexMark.start(at: first) }
            presentedAccountId = accountId
            presentedSort = sort
            #if DEBUG
            UITestRouteSession.shared.loaded("on-device")
            #endif
        }
    }

    /// Scrolls to the first song under `letter`, or under the next letter that has one.
    private func jump(
        to letter: String, starts: [String: String], first: String?, proxy: ScrollViewProxy, animated: Bool = true
    ) {
        let order = LetterIndexNavigation.letters
        let held = order.filter { starts[$0] != nil }
        let wanted = order.firstIndex(of: letter) ?? 26
        guard let target = held.first(where: { (order.firstIndex(of: $0) ?? 26) >= wanted }) ?? held.last,
            let id = starts[target]
        else { return }
        indexMark.jump(to: target)
        coasting.stop()
        withAnimation(animated && !reduceMotion ? .smooth(duration: 0.25) : nil) {
            // The list's first song is the top of the page, title included.
            if id == first {
                proxy.scrollTo(LibraryPageHeader.topID, anchor: .top)
            } else {
                proxy.scrollTo(id, anchor: .top)
            }
        }
    }
}

private struct OnDeviceLayoutID: Equatable {
    let accountId: UUID?
    let itemsRevision: UUID
    let cachedIDs: [String]
    let sort: OnDeviceSort
    let isReady: Bool
}

private struct OnDeviceLibrary: Sendable {
    var albums: [OnDeviceAlbum] = []
    var tracks: [PlayableTrack] = []
    /// Some of the songs are streamed from a service, or can be: their rows carry a mark.
    var holdsStreamedSongs = false
    /// Sorted by title: the first song under each letter, for the A–Z slider.
    var letterStarts: [String: String] = [:]

    init() {}

    /// Cached songs that aren't also downloaded, listed like downloads; "Recently added" sorts them by their last play.
    static func items(for cached: [SongCacheItem], excluding downloaded: [DownloadItem]) -> [DownloadItem] {
        let downloadedIDs = Set(downloaded.map(\.id))
        return cached.filter { !downloadedIDs.contains($0.track.id) }.map {
            DownloadItem(track: $0.track, state: .downloaded(bytes: 0), quality: .original, addedAt: $0.lastPlayed)
        }
    }

    init(downloads: [DownloadItem], kept: [DownloadItem], sort: OnDeviceSort) {
        var listed = ListedSongs()
        var completed = downloads.filter(\.isDownloaded)
        for item in completed { _ = listed.add(item.track) }
        completed += kept.filter { listed.add($0.track) }
        holdsStreamedSongs = completed.contains { $0.id.hasPrefix("ext-") }
        // One plain list of songs, as on the Songs page, unless the listener sorts by album (before, every
        // song sat under its own album's heading, a single from "After All" under "After All").
        guard sort == .album else {
            let ordered = completed.sorted { lhs, rhs in
                if sort == .recentlyAdded, lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
                if sort == .artist {
                    let artists = lhs.track.artist.localizedStandardCompare(rhs.track.artist)
                    if artists != .orderedSame { return artists == .orderedAscending }
                }
                let titles = lhs.track.title.localizedStandardCompare(rhs.track.title)
                if titles != .orderedSame { return titles == .orderedAscending }
                return lhs.id < rhs.id
            }
            tracks = ordered.map(\.track)
            guard sort == .title else {
                albums =
                    ordered.isEmpty
                    ? []
                    : [
                        OnDeviceAlbum(
                            id: OnDeviceAlbumID(albumId: nil, title: nil, artist: nil), title: "", artist: "",
                            items: ordered,
                            addedAt: .distantPast, showsHeader: false
                        )
                    ]
                return
            }
            // By title the list stands under letter headings, as the Songs page does: one group for each run of
            // songs filed under the same letter, in the list's own order.
            for item in ordered {
                let letter = LetterIndexNavigation.letter(of: item.track.title)
                if letterStarts[letter] == nil { letterStarts[letter] = item.id }
                if albums.last?.letter == letter {
                    albums[albums.count - 1].items.append(item)
                } else {
                    albums.append(
                        OnDeviceAlbum(
                            id: OnDeviceAlbumID(albumId: nil, title: "letter \(letter) \(albums.count)", artist: nil),
                            title: "", artist: "", items: [item], addedAt: .distantPast, showsHeader: false,
                            letter: letter
                        ))
                }
            }
            return
        }
        let groups = Dictionary(grouping: completed) { item in
            let track = item.track
            if let albumId = track.albumId, !albumId.isEmpty {
                return OnDeviceAlbumID(albumId: albumId, title: nil, artist: nil)
            }
            return OnDeviceAlbumID(albumId: nil, title: track.album, artist: track.artist)
        }
        albums = groups.map { id, items in
            let ordered = items.sorted { lhs, rhs in
                // Within an album, the album's own order.
                let places = (lhs.track.discNumber ?? 1, lhs.track.trackNumber ?? .max)
                let others = (rhs.track.discNumber ?? 1, rhs.track.trackNumber ?? .max)
                if places != others { return places < others }
                let titles = lhs.track.title.localizedStandardCompare(rhs.track.title)
                if titles != .orderedSame { return titles == .orderedAscending }
                return lhs.id < rhs.id
            }
            let representative = items.min { $0.id < $1.id }?.track
            let title = representative?.album?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return OnDeviceAlbum(
                id: id,
                title: MediaTitleFormatting.album(title),
                artist: MediaTitleFormatting.artist(representative?.artist),
                items: ordered,
                addedAt: items.map(\.addedAt).max() ?? .distantPast
            )
        }
        .sorted { lhs, rhs in
            let titles = lhs.title.localizedStandardCompare(rhs.title)
            if titles != .orderedSame { return titles == .orderedAscending }
            let artists = lhs.artist.localizedStandardCompare(rhs.artist)
            if artists != .orderedSame { return artists == .orderedAscending }
            return (lhs.items.first?.id ?? "") < (rhs.items.first?.id ?? "")
        }
        tracks = albums.flatMap { $0.items.map(\.track) }
    }
}

private enum OnDeviceSort: String, CaseIterable, Sendable {
    case title, artist, album, recentlyAdded

    var title: String {
        switch self {
        case .title: String(localized: "Title", comment: "Library sort order.")
        case .artist: String(localized: "Artist", comment: "Library sort order.")
        case .album: String(localized: "Album", comment: "Library sort order.")
        case .recentlyAdded: String(localized: "Recently added", comment: "Library sort order.")
        }
    }
}

private struct OnDeviceAlbumID: Hashable, Sendable {
    let albumId: String?
    let title: String?
    let artist: String?
}

private struct OnDeviceAlbum: Identifiable, Sendable {
    let id: OnDeviceAlbumID
    let title: String
    let artist: String
    var items: [DownloadItem]

    let addedAt: Date
    /// False for the one plain list of songs, which has no album above it.
    var showsHeader = true
    /// The letter a group of the list by title stands under; nil in every other order.
    var letter: String?
}

private struct OnDeviceSongRow: View {
    let track: PlayableTrack
    /// In the plain list a song says its album in its second line, as on the Songs page.
    var namesAlbum = false
    var keepsMarkRoom = false
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    let isCurrent: Bool
    let isPlaying: Bool
    let play: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 0) {
            button
            SongRowMoreButton(song: LibraryTrack(track: track), loadsFavorite: true)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)
                .padding(.leading, 56)
        }
    }

    private var button: some View {
        Button(action: play) {
            SongRowLabel(
                song: LibraryTrack(track: track), subtitle: byline, isCurrent: isCurrent, marksOwnSongs: false,
                keepsMarkRoom: keepsMarkRoom,
                besideAlbum: namesAlbum ? MediaTitleFormatting.artist(track.artist) : nil)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Play this downloaded song")
    }

    private var byline: String {
        let artist = MediaTitleFormatting.artist(track.artist)
        guard namesAlbum, let album = track.album.map({ MediaTitleFormatting.album($0) }), !album.isEmpty else {
            return artist
        }
        return artist.isEmpty ? album : "\(artist)\u{00A0}·\u{00A0}\(album)"
    }

    private var accessibilityLabel: String {
        var parts = [MediaTitleFormatting.song(track.title), byline]
        if let duration = track.duration {
            parts.append(AlbumFormatting.trackDuration(duration))
        }
        parts.append(String(localized: "Downloaded"))
        if isCurrent { parts.append(isPlaying ? String(localized: "Now playing") : String(localized: "Paused")) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

#if DEBUG
private struct OnDevicePreview: View {
    var body: some View {
        OnDeviceContent(
            accountId: nil,
            items: [
                item(
                    "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes", album: "Paper Moons", duration: 224
                ),
                item("lantern-hour", title: "Lantern Hour", artist: "Juno Reyes", album: "Paper Moons", duration: 198),
                item("halcyon", title: "Halcyon Days", artist: "Marlowe Kane", album: "Halcyon Days", duration: 247),
            ],
            itemsRevision: UUID(),
            cachedIDs: [],
            isReady: true,
            currentTrackId: "two-moons",
            isPlaying: true,
            play: { _, _, _ in },
            rowContent: { $0 }
        )
        .navigationTitle(ThisDevice.onThis)
        .hiddenNavigationTitle()
    }

    private func item(
        _ id: String, title: String, artist: String, album: String, duration: TimeInterval
    ) -> DownloadItem {
        DownloadItem(
            track: PlayableTrack(
                id: id, title: title, artist: artist, album: album, albumId: album, duration: duration),
            state: .downloaded(bytes: 28_000_000),
            quality: .original,
            addedAt: Date(timeIntervalSince1970: 1_793_620_800)
        )
    }
}

/// `fixture-on-device`: On this iPhone with three made-up downloads and no server.
/// `fixture-on-device-many`: with enough made-up downloads for the A–Z slider (some letters left empty).
struct OnDeviceFixtureScreen: View {
    var many = false

    var body: some View {
        SongRowsPreview {
            NavigationStack {
                if many { OnDeviceManyPreview() } else { OnDevicePreview() }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct OnDeviceManyPreview: View {
    var body: some View {
        OnDeviceContent(
            accountId: nil,
            items: Self.items,
            itemsRevision: Self.revision,
            cachedIDs: [],
            isReady: true,
            currentTrackId: nil,
            isPlaying: false,
            play: { _, _, _ in },
            rowContent: { $0 }
        )
        .navigationTitle(ThisDevice.onThis)
        .hiddenNavigationTitle()
    }

    private static let revision = UUID()
    private static let items: [DownloadItem] = {
        let words = [
            "Amber", "Atlas", "Borrowed", "Cartographer", "Cinder", "Dovetail", "Ember", "Fieldwork", "Glasshouse",
            "Halcyon", "Harbor", "Inkwell", "Juniper", "Kindling", "Lantern", "Marigold", "Nightjar", "Orchard",
            "Paper", "Quarry", "Rosewater", "Saltwater", "Tidewater", "Umber", "Wildfire", "Yarrow", "99 Lanterns",
        ]
        return words.enumerated().flatMap { index, word in
            ["Hours", "Roads", "Weather"].enumerated().map { part, second in
                DownloadItem(
                    track: PlayableTrack(
                        id: "many-\(index)-\(part)", title: "\(word) \(second)", artist: "The Lantern Choir",
                        album: "Ember Season", albumId: "ember-season", duration: TimeInterval(180 + index * 3 + part)
                    ),
                    state: .downloaded(bytes: 9_000_000), quality: .original,
                    addedAt: Date(timeIntervalSince1970: 1_793_620_800 + TimeInterval(index * 60 + part))
                )
            }
        }
    }()
}

#Preview("On device") {
    SongRowsPreview {
        NavigationStack { OnDevicePreview() }
    }
}

#Preview("Accessible on device") {
    SongRowsPreview {
        NavigationStack { OnDevicePreview() }
            .dynamicTypeSize(.accessibility3)
    }
}

#Preview("Nothing downloaded") {
    NavigationStack {
        OnDeviceContent(
            accountId: nil, items: [], itemsRevision: UUID(), cachedIDs: [], isReady: true,
            currentTrackId: nil, isPlaying: false, play: { _, _, _ in }, rowContent: { $0 }
        )
    }
}
#endif
