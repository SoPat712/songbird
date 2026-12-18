import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// What Home and the Library pages share to stay the same pages offline: they are drawn from
/// what they last saved, what is on the phone is in full color and plays, the rest keeps its cover, greyed.
@MainActor
enum OfflinePages {
    /// Whether the current account's pages are drawn from what they saved and ask the server nothing: Offline mode
    /// is on, or the server doesn't answer.
    static func isOffline(accounts: AccountManager, downloads: DownloadManager = .shared) -> Bool {
        isOffline(accountID: accounts.currentAccountId, downloads: downloads)
    }

    /// The same by the account alone, for a page's model, which is handed the account it loads for.
    static func isOffline(accountID: UUID?, downloads: DownloadManager = .shared) -> Bool {
        guard let accountID else { return false }
        let memory = OfflineModeMemory.shared
        let knowsAccount = downloads.accountId == accountID
        // Until this account's download settings have been read, its switch is whatever it last was.
        if memory.isOn(for: accountID), !(knowsAccount && memory.isConfirmed(for: accountID)) { return true }
        return knowsAccount && downloads.isOffline
    }

    /// What a pull to refresh does on a page drawn from saved data: the server is looked for again, and the page
    /// loads by itself once it answers. In Offline mode nothing is asked.
    static func lookForServer(accounts: AccountManager, downloads: DownloadManager = .shared) async {
        guard let accountID = accounts.currentAccountId, downloads.accountId == accountID,
            !downloads.settings.offlineMode, !OfflineModeMemory.shared.isOn(for: accountID)
        else { return }
        await downloads.refresh()
    }

    /// What a page plays offline: only its songs that are on this iPhone, the tapped one keeping its place among
    /// them. Nil when none of them is here, or when the tapped one isn't: another song doesn't start in its place.
    static func onPhone(
        _ tracks: [PlayableTrack], startingAt index: Int?, accountID: UUID?
    ) -> (tracks: [PlayableTrack], start: Int?)? {
        OnPhoneLibrary.shared.index(accountID: accountID).playable(tracks, startingAt: index)
    }
}

/// The current account's `OnPhoneIndex`, made from its downloads and the songs kept from listening, and made again
/// only when those change. A page reads it once in its body and hands it to its rows through the environment.
@MainActor
final class OnPhoneLibrary {
    static let shared = OnPhoneLibrary()

    private struct Key: Equatable {
        let accountID: UUID
        let downloads: UUID
        let collections: Int
        let kept: Int
        let newestKept: String?
        let oldestKept: String?
    }

    private var key: Key?
    private var index = OnPhoneIndex()
    private var songs: [PlayableTrack] = []

    /// What is on the phone for `accountID`.
    func index(
        accountID: UUID?, downloads: DownloadManager = .shared, cachedSongs: CachedSongsIndex = .shared
    ) -> OnPhoneIndex {
        update(accountID: accountID, downloads: downloads, cachedSongs: cachedSongs)
        return index
    }

    /// Every song on the phone, downloads first, then the songs kept from listening: what Shuffle plays offline.
    func tracks(
        accountID: UUID?, downloads: DownloadManager = .shared, cachedSongs: CachedSongsIndex = .shared
    ) -> [PlayableTrack] {
        update(accountID: accountID, downloads: downloads, cachedSongs: cachedSongs)
        return songs
    }

    /// An album's page made from its songs on this iPhone, in the album's order: what the page shows offline when
    /// nothing was saved for it, as for an album downloaded from a list without ever being opened.
    func album(id: String, accountID: UUID?) -> AlbumDetail? {
        let songs = tracks(accountID: accountID).filter { $0.albumId == id }.sorted {
            ($0.discNumber ?? 1, $0.trackNumber ?? .max, $0.title) < (
                $1.discNumber ?? 1, $1.trackNumber ?? .max, $1.title
            )
        }
        guard let first = songs.first else { return nil }
        let summary = AlbumSummary(
            id: id, title: first.album ?? "", artist: first.artist, artworkURL: first.artworkURL, songCount: songs.count
        )
        return AlbumDetail(
            summary: summary, genres: [], songCount: songs.count,
            totalDuration: songs.reduce(0) { $0 + ($1.duration ?? 0) }, playCount: 0, quality: nil, releaseDate: nil,
            label: nil, tracks: songs.map { LibraryTrack(track: $0) }, moreFromArtist: []
        )
    }

    /// The albums with songs on this iPhone, by title: what Albums shows offline when it never saved its list, as
    /// after signing in and going offline without opening it, where it showed only empty places.
    func albums(accountID: UUID?) -> [AlbumSummary] {
        var seen: [String: AlbumSummary] = [:]
        for song in tracks(accountID: accountID) {
            guard let id = song.albumId, !id.isEmpty else { continue }
            if var album = seen[id] {
                album.songCount = (album.songCount ?? 0) + 1
                seen[id] = album
            } else {
                seen[id] = AlbumSummary(
                    id: id, title: song.album ?? "", artist: song.artist, artworkURL: song.artworkURL,
                    songCount: 1
                )
            }
        }
        return seen.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// An artist's songs on this iPhone, grouped by album, then in each album's order.
    func songs(by artist: ArtistSummary, accountID: UUID?) -> [PlayableTrack] {
        OnPhoneIndex.songs(by: artist, in: tracks(accountID: accountID)).sorted {
            ($0.album ?? "", $0.discNumber ?? 1, $0.trackNumber ?? .max, $0.title)
                < ($1.album ?? "", $1.discNumber ?? 1, $1.trackNumber ?? .max, $1.title)
        }
    }

    /// An artist's page made from the artist's songs on this iPhone: what the page shows offline when nothing was
    /// saved for it. The songs stand where the top songs do, and their albums are the albums.
    func artist(_ summary: ArtistSummary, accountID: UUID?) -> ArtistDetail? {
        let songs = songs(by: summary, accountID: accountID)
        guard !songs.isEmpty else { return nil }
        var seen: Set<String> = []
        let albums = songs.compactMap { song -> AlbumSummary? in
            guard let id = song.albumId, seen.insert(id).inserted else { return nil }
            return AlbumSummary(
                id: id, title: song.album ?? "", artist: song.artist, artworkURL: song.artworkURL,
                songCount: songs.count(where: { $0.albumId == id })
            )
        }
        return ArtistDetail(
            summary: summary, genres: [], playCount: 0, latestRelease: nil,
            topSongs: songs.map { LibraryTrack(track: $0) }, albums: albums, isFavorite: false
        )
    }

    /// The artists with songs on this iPhone, by name: what Artists shows offline when it never saved its list.
    /// An artist's picture isn't kept, so the row draws its own stand-in. A song keeps only its whole credit
    /// ("Hoodie Allen & Connor Price") beside its main artist's id, so the shortest credit of an artist's songs
    /// names it: splitting on "&" would cut names like "Simon & Garfunkel".
    func artists(accountID: UUID?) -> [ArtistSummary] {
        var seen: [String: ArtistSummary] = [:]
        for song in tracks(accountID: accountID) {
            guard let id = song.artistId, !id.isEmpty else { continue }
            if var artist = seen[id] {
                artist.songCount = (artist.songCount ?? 0) + 1
                if song.artist.count < artist.name.count { artist.name = song.artist }
                seen[id] = artist
            } else {
                seen[id] = ArtistSummary(id: id, name: song.artist, songCount: 1)
            }
        }
        return seen.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The playlists downloaded whole, by name: what Playlists shows offline when it never saved its list.
    func playlists(accountID: UUID?, downloads: DownloadManager = .shared) -> [PlaylistSummary] {
        guard let accountID, downloads.accountId == accountID else { return [] }
        return downloads.collections.filter { $0.kind == .playlist && !$0.tracks.isEmpty }.map { collection in
            PlaylistSummary(
                id: collection.itemId, name: collection.title, songCount: collection.tracks.count,
                duration: collection.tracks.reduce(0) { $0 + ($1.duration ?? 0) }, artworkURL: collection.artworkURL
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// A playlist that was downloaded whole, as its page: every song it was downloaded with, in the playlist's
    /// order. `summary` is the page's own, when it has one; a download keeps only the name and the cover.
    func playlist(
        id: String, summary: PlaylistSummary?, accountID: UUID?, downloads: DownloadManager = .shared
    ) -> PlaylistDetail? {
        guard let accountID, downloads.accountId == accountID,
            let collection = downloads.collections.first(where: { $0.kind == .playlist && $0.itemId == id })
        else {
            return nil
        }
        let songs = collection.tracks
        guard !songs.isEmpty else { return nil }
        let summary =
            summary
            ?? PlaylistSummary(
                id: id, name: collection.title, songCount: songs.count,
                duration: songs.reduce(0) { $0 + ($1.duration ?? 0) }, artworkURL: collection.artworkURL
            )
        // A download doesn't keep each entry's own id. The song's place stands in for it: nothing is moved or
        // removed offline, and the same song may be in a playlist twice.
        let entries = songs.enumerated().map {
            PlaylistDetail.Entry(id: "\($0.offset):\($0.element.id)", song: LibraryTrack(track: $0.element))
        }
        return PlaylistDetail(summary: summary, entries: entries, canEdit: false)
    }

    private func update(accountID: UUID?, downloads: DownloadManager, cachedSongs: CachedSongsIndex) {
        guard let accountID else {
            key = nil
            index = OnPhoneIndex()
            songs = []
            return
        }
        let downloaded = downloads.accountId == accountID ? downloads.downloadedItems : []
        let collections = downloads.accountId == accountID ? downloads.collections : []
        let kept = cachedSongs.accountId == accountID ? cachedSongs.songs : []
        let next = Key(
            accountID: accountID, downloads: downloads.downloadedItemsRevision, collections: collections.count,
            kept: kept.count, newestKept: kept.first?.track.id, oldestKept: kept.last?.track.id
        )
        guard next != key else { return }
        key = next
        var seen: Set<String> = []
        songs = (downloaded.map(\.track) + kept.map(\.track)).filter { seen.insert($0.id).inserted }
        let whole = collections.compactMap { collection -> OnPhoneCollection? in
            switch collection.kind {
            case .album: return OnPhoneCollection(kind: .album, id: collection.itemId, songIDs: collection.itemIds)
            case .playlist:
                return OnPhoneCollection(kind: .playlist, id: collection.itemId, songIDs: collection.itemIds)
            // Loose songs and favorites are counted song by song.
            default: return nil
            }
        }
        index = OnPhoneIndex(tracks: songs, collections: whole)
    }
}

private struct OnPhoneIndexKey: EnvironmentKey {
    static let defaultValue: OnPhoneIndex? = nil
}

extension EnvironmentValues {
    /// What is on the phone, while the page is drawn from saved data. Nil while the server answers, when everything
    /// is in full color.
    var onPhoneIndex: OnPhoneIndex? {
        get { self[OnPhoneIndexKey.self] }
        set { self[OnPhoneIndexKey.self] = newValue }
    }
}

extension View {
    /// Offline, a tile for something that isn't on the phone keeps its place and its cover, greyed. Its menu and
    /// its own tap are off; given `opening`, an album or a playlist, a tap still opens that page, which shows what
    /// the phone kept of it, greyed, or its shape with empty rows.
    /// Without it the tile doesn't open, as a release that isn't in the library.
    func offlineDimmed(_ isUnavailable: Bool, opening value: AnyHashable? = nil) -> some View {
        modifier(OfflineDimming(isUnavailable: isUnavailable, opening: value))
    }

    /// The same for a tile whose page is opened by an action of the page's own, as a mix's is: greyed, a tap
    /// anywhere on it runs `open`.
    func offlineDimmed(_ isUnavailable: Bool, open: @escaping @MainActor () -> Void) -> some View {
        modifier(OfflineDimming(isUnavailable: isUnavailable, open: open))
    }

    /// Greys a song row's cover while its page is drawn from saved data and the song isn't on the phone. The row's
    /// own dimming and its "isn't downloaded" note come with its song menu (`SongDownloadStatus`).
    func offlineSongCover(_ songID: String) -> some View {
        modifier(OfflineSongCover(songID: songID))
    }
}

/// How far what isn't on the phone is greyed while offline. A little colour stays
/// (it was no colour at 0.45, which greyed out too much).
enum OfflineDim {
    static let saturation = 0.35
    static let opacity = 0.7
    /// A song row keeps its words readable; its cover is greyed like a tile's.
    static let rowOpacity = 0.6
}

private struct OfflineDimming: ViewModifier {
    let isUnavailable: Bool
    var opening: AnyHashable?
    var open: (@MainActor () -> Void)?
    @Environment(BrowseRouter.self) private var router: BrowseRouter?

    /// What a tap on the greyed tile does, when it opens anything.
    private var opens: (@MainActor () -> Void)? {
        if let open { return open }
        guard let opening, let router else { return nil }
        return { router.show(opening) }
    }

    func body(content: Content) -> some View {
        content
            .saturation(isUnavailable ? OfflineDim.saturation : 1)
            .opacity(isUnavailable ? OfflineDim.opacity : 1)
            .disabled(isUnavailable)
            .overlay {
                // Over the tile, which is off: the tap opens the page and nothing else of the tile answers.
                if isUnavailable, let opens {
                    Button {
                        opens()
                    } label: {
                        Color.clear.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open")
                    .accessibilityHint("Not downloaded. Shows what this \(ThisDevice.name) kept of it.")
                }
            }
            // Beside the tile's own label and value, as a song row says how its download stands.
            .accessibilityCustomContent(
                AccessibilityCustomContentKey("Download status"), isUnavailable ? Text("Not downloaded") : nil,
                importance: .high
            )
    }
}

private struct OfflineSongCover: ViewModifier {
    let songID: String
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var cachedSongs = CachedSongsIndex.shared

    func body(content: Content) -> some View {
        content.saturation(isUnavailable ? OfflineDim.saturation : 1)
    }

    private var isUnavailable: Bool {
        guard let onPhone, !onPhone.holds(song: songID) else { return false }
        // A song kept from listening before its details were stored is known to the cache by id alone.
        return !(cachedSongs.accountId == accounts?.currentAccountId && cachedSongs.contains(songID))
    }
}

/// A list's or a grid's own shape, drawn empty and still: what a page shows offline where nothing was ever saved
/// for it. It doesn't shimmer, as nothing is on its way.
struct SavedPagePlaceholder: View {
    var layout: ShimmerSkeleton.Layout = .rows
    var count = 6
    var artworkSize: CGFloat = 44
    var artworkCornerRadius: CGFloat = SongbirdRadius.coverRow
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if layout == .grid {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: AlbumGrid.columnSpacing, alignment: .top),
                        count: dynamicTypeSize.isAccessibilitySize ? 1 : 2
                    ),
                    alignment: .leading, spacing: AlbumGrid.rowSpacing
                ) {
                    ForEach(0..<count, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 6) {
                            RoundedRectangle(cornerRadius: SongbirdRadius.cover)
                                .fill(Color(.systemGray5))
                                .aspectRatio(1, contentMode: .fit)
                            ShimmerSkeletonBar(width: 110, height: 15)
                            ShimmerSkeletonBar(width: 80, height: 12)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in
                        ShimmerSkeletonRow(
                            layout: layout, index: index, artworkSize: artworkSize,
                            artworkCornerRadius: artworkCornerRadius
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Nothing saved to show offline")
    }
}
