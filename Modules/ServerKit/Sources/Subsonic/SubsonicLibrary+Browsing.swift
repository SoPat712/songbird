import Foundation
import SongbirdModels
import SubsonicAPI

extension SubsonicLibrary {
    /// Returns albums in the requested server order with a continuation estimate when totals are absent.
    public func albums(
        sort: AlbumSort = .recentlyAdded, startIndex: Int, limit: Int
    ) async throws -> (albums: [AlbumSummary], total: Int) {
        try validatePage(startIndex: startIndex, limit: limit)
        try await prepare()
        if connection.musicFolderIds.count > 1 || sort == .year || limit > 500 {
            let all = try await allAlbums()
            let values = sortedAlbums(sort == .mostPlayed ? all.filter(Self.wasPlayed) : all, sort: sort)
            return (try page(values, startIndex: startIndex, limit: limit).map(albumSummary), values.count)
        }
        let type: AlbumListType
        switch sort {
        case .recentlyAdded: type = .newest
        case .title: type = .alphabeticalByName
        case .artist: type = .alphabeticalByArtist
        case .year: type = .byYear
        case .mostPlayed: type = .frequent
        }
        let found = try await client.getAlbumList2Page(
            type: type, size: limit, offset: startIndex, musicFolderId: connection.musicFolderIds.first
        )
        let values = found.items
        if sort == .mostPlayed {
            // The list goes on with the albums nobody has played: it ends at the first of those.
            let played = Array(values.prefix(while: Self.wasPlayed))
            let isWhole = played.count < values.count || found.received < limit
            return (played.map(albumSummary), startIndex + played.count + (isWhole ? 0 : 1))
        }
        let next = startIndex.addingReportingOverflow(values.count)
        guard !next.overflow, next.partialValue < Int.max else { throw SubsonicLibraryError.invalidPage }
        // The page carries no total. Library's counts have usually read every album by now; before that, one more
        // than loaded says only that more may follow.
        if !values.isEmpty, let known = await state.albums.known(revision: state.revision)?.count,
            known > next.partialValue
        {
            return (values.map(albumSummary), known)
        }
        return (values.map(albumSummary), next.partialValue + (found.received == limit ? 1 : 0))
    }

    /// Loads an album's songs, audio metadata and optional other releases by its artist.
    public func album(id: String, includesMoreFromArtist: Bool = true) async throws -> AlbumDetail {
        try await prepare()
        let value = try await client.getAlbum(id: id)
        let songs = (value.song ?? []).sorted(by: Self.albumSongOrder)
        let tracks = songs.map { libraryTrack($0, album: value) }
        let quality = songs.map(audioQuality).max {
            ($0.isLossless ? 1 : 0, $0.bitDepth ?? 0, $0.sampleRate ?? 0, $0.bitrate ?? 0)
                < ($1.isLossless ? 1 : 0, $1.bitDepth ?? 0, $1.sampleRate ?? 0, $1.bitrate ?? 0)
        }
        return AlbumDetail(
            summary: albumSummary(value), genres: Self.genres(value.genres, fallback: value.genre),
            songCount: value.songCount > 0 ? value.songCount : songs.count,
            totalDuration: TimeInterval(
                value.duration > 0 ? value.duration : songs.reduce(0) { $0 + max(0, $1.duration ?? 0) }),
            playCount: value.playCount ?? tracks.reduce(0) { $0 + $1.playCount }, quality: quality,
            releaseDate: Self.date(value.releaseDate) ?? Self.date(value.originalReleaseDate),
            label: value.recordLabels?.first?.name, tracks: tracks,
            moreFromArtist: includesMoreFromArtist ? try await otherAlbums(value) : []
        )
    }

    /// Loads other albums by the album's artist, newest first.
    public func moreFromArtist(ofAlbum id: String) async throws -> [AlbumSummary] {
        try await prepare()
        let album = try await client.getAlbum(id: id)
        return try await otherAlbums(album)
    }

    /// Returns artists, sorting recently added artists by their newest library album when requested.
    public func artists(
        sort: ArtistSort = .name, startIndex: Int, limit: Int
    ) async throws -> (artists: [ArtistSummary], total: Int) {
        try validatePage(startIndex: startIndex, limit: limit)
        try await prepare()
        var values = try await allArtists()
        if sort == .recentlyAdded {
            var latest: [String: Date] = [:]
            for album in try await allAlbums() {
                guard let id = album.artistId, let created = album.created?.known else { continue }
                latest[id] = max(latest[id] ?? .distantPast, created)
            }
            values.sort {
                let left = latest[$0.id] ?? .distantPast
                let right = latest[$1.id] ?? .distantPast
                return left != right ? left > right : Self.artistOrder($0, $1)
            }
        } else {
            values.sort(by: Self.artistOrder)
        }
        return (try page(values, startIndex: startIndex, limit: limit).map(artistSummary), values.count)
    }

    /// Loads an artist's identity and cover art without fetching every album's songs.
    public func artistSummary(id: String) async throws -> ArtistSummary {
        try await prepare()
        return artistSummary(try await client.getArtist(id: id))
    }

    /// Loads an artist's releases and top songs, falling back to their library play counts.
    public func artist(id: String) async throws -> ArtistDetail {
        try await prepare()
        let value = try await client.getArtist(id: id)
        var releases = sortedAlbums(value.album ?? [], sort: .year)
        if !connection.musicFolderIds.isEmpty {
            let allowed = Set(try await allAlbums().map(\.id))
            releases = releases.filter { allowed.contains($0.id) }
        }
        var songs: [Song] = []
        if SubsonicConnection.apiVersion(connection.serverCapabilities?.apiVersion ?? "", atLeast: 1, 13) {
            do {
                songs = try await client.getTopSongs(artist: value.name, count: 50)
            } catch {
                // Top songs come from an outside service on most servers; its trouble must not hide the albums.
                try Task.checkCancellation()
            }
        }
        if !songs.isEmpty, !connection.musicFolderIds.isEmpty {
            let allowed = Set(try await allSongs().map(\.id))
            songs = songs.filter { allowed.contains($0.id) }
        }
        if songs.isEmpty {
            songs = try await songsForArtist(value).sorted {
                if ($0.playCount ?? 0) != ($1.playCount ?? 0) { return ($0.playCount ?? 0) > ($1.playCount ?? 0) }
                return Self.songOrder($0, $1, sort: .album)
            }
        }
        let summaries = releases.map(albumSummary)
        return ArtistDetail(
            summary: artistSummary(value),
            genres: Array(Set(releases.flatMap { Self.genres($0.genres, fallback: $0.genre) })).sorted(),
            playCount: releases.reduce(0) { $0 + ($1.playCount ?? 0) }, latestRelease: summaries.first,
            topSongs: songs.prefix(50).map { libraryTrack($0) }, albums: summaries, isFavorite: value.starred != nil
        )
    }

    /// Returns a sorted song page; catalog paging supplies exact totals despite Subsonic omitting them.
    public func songs(
        sort: SongSort = .title, startIndex: Int, limit: Int
    ) async throws -> (songs: [LibraryTrack], total: Int) {
        try validatePage(startIndex: startIndex, limit: limit)
        try await prepare()
        let catalog = try await songCatalog()
        let positions = await state.songOrder.positions(of: catalog, sort: sort)
        let shown = try page(positions, startIndex: startIndex, limit: limit)
        return (shown.map { libraryTrack(catalog.value[$0]) }, positions.count)
    }

    /// Loads original audio properties, replay gain and contributor credits for one song.
    public func songDetail(id: String) async throws -> SongDetail {
        try await prepare()
        let song = try await client.getSong(id: id)
        let mapped = libraryTrack(song)
        var credits = (song.contributors ?? []).map { Credit(role: $0.role, names: [$0.artist.name]) }
        if credits.isEmpty, let composer = Self.nonempty(song.displayComposer) {
            credits.append(Credit(role: "composer", names: [composer]))
        }
        return SongDetail(
            song: mapped, albumTitle: song.album, year: song.year, quality: audioQuality(song),
            lastPlayed: song.played?.known, credits: credits, genres: Self.genres(song.genres, fallback: song.genre),
            tags: song.moods ?? [], trackNumber: song.track, discNumber: song.discNumber,
            duration: mapped.track.duration, bitrate: mapped.track.bitrate,
            fileSize: song.size.flatMap { Int64(exactly: $0) },
            channels: song.channelCount, loudness: mapped.track.trackGain.map(SongDetail.Loudness.gain),
            dateAdded: song.created?.known, isrc: song.isrc?.first,
            artists: (mapped.track.artists ?? []).map { ArtistSummary(id: $0.id, name: $0.name) }
        )
    }

    /// Starts a shuffle's deterministic catalog continuation in the selected sort order.
    public func shuffleStart(
        sort: SongSort = .title, limit: Int = 200
    ) async throws -> (songs: [LibraryTrack], total: Int, nextStartIndex: Int) {
        let value = try await songs(sort: sort, startIndex: 0, limit: limit)
        return (value.songs, value.total, value.songs.count)
    }

    /// Returns an artist's songs in album, disc and track order, preserving the selected folder scope.
    public func artistSongs(id: String, startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int)
    {
        try validatePage(startIndex: startIndex, limit: limit)
        try await prepare()
        let artist = try await client.getArtist(id: id)
        let values = try await songsForArtist(artist).sorted { Self.songOrder($0, $1, sort: .album) }
        return (try page(values, startIndex: startIndex, limit: limit).map { libraryTrack($0) }, values.count)
    }

    /// Reports that Subsonic has no server-side title offset lookup.
    public func songOffset(before letter: String) async throws -> Int { throw SongOffsetError.unavailable }

    /// Counts songs in title bounds within the selected music folders. "[" stands for what comes after the letters, as in
    /// a server's order; in this one it comes before them itself.
    public func musicLibrarySongCount(before: String?, atOrAfter: String?) async throws -> Int {
        try await prepare()
        return try await allSongs().filter { song in
            let title = song.sortName ?? song.title
            return (before.map { Self.isTitle(title, before: $0) } ?? true)
                && (atOrAfter.map { $0 == "[" ? Self.isAfterLetters(title) : !Self.isTitle(title, before: $0) } ?? true)
        }.count
    }

    private static func isTitle(_ title: String, before bound: String) -> Bool {
        title.localizedStandardCompare(bound) == .orderedAscending
    }

    static func isAfterLetters(_ title: String) -> Bool {
        guard !isTitle(title, before: "Z"), let first = title.first else { return false }
        let letter = String(first).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return !("a"..."z").contains(letter.prefix(1))
    }

    /// Returns matching genre names, restricting them to selected folders when necessary.
    public func musicGenres(matching term: String, limit: Int = 20) async throws -> [String] {
        guard limit > 0 else { return [] }
        try await prepare()
        let names: [String]
        if connection.musicFolderIds.isEmpty {
            names = try await client.getGenres().map(\.value)
        } else {
            names = try await allSongs().flatMap { Self.genres($0.genres, fallback: $0.genre) }
        }
        return Array(Set(names)).filter { term.isEmpty || $0.localizedCaseInsensitiveContains(term) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }.prefix(limit).map { $0 }
    }

    /// Returns songs tagged with a genre, paging through each selected folder.
    public func genreSongs(named genre: String, limit: Int = 200) async throws -> [LibraryTrack] {
        guard limit > 0 else { return [] }
        try await prepare()
        var values: [Song] = []
        for folder in connection.folderScopes {
            var offset = 0
            var seen: Set<String> = []
            while values.count < limit {
                try Task.checkCancellation()
                let count = min(500, limit - values.count)
                let batch = try await client.getSongsByGenre(genre, count: count, offset: offset, musicFolderId: folder)
                let previous = seen.count
                seen.formUnion(batch.map(\.id))
                guard batch.isEmpty || seen.count > previous else { throw URLError(.cannotParseResponse) }
                values = Self.unique(values + batch)
                offset += batch.count
                if batch.count < count { break }
            }
        }
        return values.prefix(limit).map { libraryTrack($0) }
    }

    /// Returns a decade's albums, newest first.
    public func albums(
        in decade: Decade, startIndex: Int, limit: Int
    ) async throws -> (albums: [AlbumSummary], total: Int) {
        try await albums(in: decade, sort: .newest, startIndex: startIndex, limit: limit)
    }

    /// Returns a decade's albums in the selected year or title order.
    public func albums(
        in decade: Decade, sort: MusicDecadeAlbumSort, startIndex: Int, limit: Int
    ) async throws -> (albums: [AlbumSummary], total: Int) {
        try validatePage(startIndex: startIndex, limit: limit)
        guard decade.startYear <= Int.max - 9 else { throw SubsonicLibraryError.invalidPage }
        try await prepare()
        let values = try await allAlbums().filter {
            guard let year = $0.year ?? $0.releaseDate?.year else { return false }
            return (decade.startYear...(decade.startYear + 9)).contains(year)
        }.sorted {
            if sort == .title { return Self.albumTitleOrder($0, $1) }
            let left = $0.year ?? $0.releaseDate?.year ?? 0
            let right = $1.year ?? $1.releaseDate?.year ?? 0
            return left != right ? (sort == .newest ? left > right : left < right) : Self.albumTitleOrder($0, $1)
        }
        return (try page(values, startIndex: startIndex, limit: limit).map(albumSummary), values.count)
    }

    /// Lists the server's selectable music folders in server order.
    public func musicLibraries() async throws -> [MusicLibrary] {
        try await prepare()
        return try await client.getMusicFolders().map { MusicLibrary(id: $0.id, name: $0.name ?? "") }
    }

    /// Loads overview sections independently so one unavailable endpoint does not hide other sections.
    public func libraryOverview() async -> LibraryOverviewSections {
        async let songs = try? songTotal()
        async let albums = try? allAlbums().count
        async let artists = try? allArtists().count
        async let lists = try? playlists().count
        async let saved = try? favoriteSongs(startIndex: 0, limit: 1).total
        async let recent = try? self.albums(sort: .recentlyAdded, startIndex: 0, limit: 6).albums
        return await LibraryOverviewSections(
            counts: LibraryCategoryCounts(
                songs: songs, albums: albums, playlists: lists, artists: artists, savedSongs: saved),
            recentlyAdded: recent
        )
    }

    /// Loads landing counts and recent stars independently.
    public func libraryLanding(limit: Int = 2) async -> LibraryLandingSections {
        async let songs = try? songTotal()
        async let albums = try? allAlbums().count
        async let lists = try? playlists().count
        async let saved = try? recentlySaved(limit: limit)
        let favorites = await saved
        return await LibraryLandingSections(
            songs: songs, albums: albums, playlists: lists, saved: favorites, hasSavedError: favorites == nil)
    }

    /// Counts catalog records using paged ID3 lists because Subsonic supplies no count endpoint.
    public func libraryCounts() async throws -> (songs: Int, albums: Int, playlists: Int) {
        try await prepare()
        async let songs = songTotal()
        async let albums = allAlbums().count
        async let lists = playlists().count
        return try await (songs, albums, lists)
    }
}

extension SubsonicLibrary {
    func allSongs() async throws -> [Song] { try await songCatalog().value }

    func songCatalog() async throws -> SubsonicCatalogCache<[Song]>.Snapshot {
        try await prepare()
        return try await state.songs.value(revision: state.revision, mark: libraryMark) { [self] in
            var values: [Song] = []
            do {
                for folder in connection.folderScopes {
                    values += try await Self.everyPage { offset in
                        let found = try await client.search3(
                            "", artistCount: 0, albumCount: 0, songCount: Self.pageSize, songOffset: offset,
                            musicFolderId: folder
                        )
                        return SubsonicPage(items: found.song ?? [], received: found.songsReceived)
                    }
                }
            } catch  where Self.emptySearchUnavailable(error) {
                values = []
            }
            // A server that searches by words finds nothing for an empty search, or refuses it.
            if values.isEmpty { values = try await songs(ofAlbums: try await allAlbums().map(\.id)) }
            return Self.unique(values).filter { $0.isDir != true && $0.isVideo != true }
        }
    }

    func allAlbums() async throws -> [AlbumID3] {
        try await prepare()
        return try await state.albums.value(revision: state.revision, mark: libraryMark) { [self] in
            var values: [AlbumID3] = []
            for folder in connection.folderScopes {
                values += try await Self.everyPage { offset in
                    try await client.getAlbumList2Page(
                        type: .alphabeticalByName, size: Self.pageSize, offset: offset, musicFolderId: folder)
                }
            }
            return Self.unique(values)
        }.value
    }

    func allArtists() async throws -> [ArtistID3] {
        try await prepare()
        return try await state.artists.value(revision: state.revision, mark: libraryMark) { [self] in
            var values: [ArtistID3] = []
            for folder in connection.folderScopes {
                try Task.checkCancellation()
                values += try await client.getArtists(musicFolderId: folder).flatMap(\.artist)
            }
            return Self.unique(values)
        }.value
    }

    /// How many songs the library holds, added up from its albums: listing every song to count them takes a request
    /// for each 500.
    func songTotal() async throws -> Int {
        let total = try await allAlbums().reduce(0) { $0 + max(0, $1.songCount) }
        return total > 0 ? total : try await allSongs().count
    }

    /// The most a server gives in one page, by the API's own limit.
    static let pageSize = 500
    /// How many pages of a long list are read at the same time. One after the other, 30,000 songs took 60 waits.
    static let pagesAtOnce = 4

    /// Loads a list to its end, in its order. A page shorter than asked for isn't the end: a server may give fewer at
    /// a time, and an item that couldn't be read is missing from it. Only an empty page is, or one that repeats what
    /// came before, from a server that ignores the offset.
    ///
    /// Once two pages were full, as many are read at once as came before, up to `pagesAtOnce`. A page of another length
    /// moves where the next one starts, so those read past it are left out and the list goes on one page at a time.
    static func everyPage<Item: Identifiable & Sendable>(
        _ load: @escaping @Sendable (Int) async throws -> SubsonicPage<Item>
    ) async throws -> [Item] where Item.ID == String {
        var values: [Item] = []
        var seen: Set<String> = []
        var offset = 0
        var mayHaveEnded = false
        var atOnce = 1
        while true {
            try Task.checkCancellation()
            var allAreFull = true
            for answer in await pages(atOnce, from: offset, load) {
                let page: SubsonicPage<Item>
                do {
                    page = try answer.get()
                } catch let error as SwiftSonicError {
                    // Some servers refuse an offset past the end instead of answering with nothing.
                    guard mayHaveEnded, case .api = error, !error.isAuthenticationFailure else { throw error }
                    return values
                }
                guard page.received > 0 else { return values }
                let new = page.items.filter { seen.insert($0.id).inserted }
                if new.isEmpty {
                    // Whole pages that repeat would leave the rest of the library out without a word.
                    guard mayHaveEnded else { throw URLError(.cannotParseResponse) }
                    return values
                }
                values += new
                offset += page.received
                mayHaveEnded = page.received < pageSize
                if page.received != pageSize {
                    allAreFull = false
                    break
                }
            }
            atOnce = allAreFull ? max(1, min(offset / pageSize, pagesAtOnce)) : 1
        }
    }

    /// This many full pages from `offset`, read at the same time and given in their order.
    private static func pages<Item: Sendable>(
        _ count: Int, from offset: Int, _ load: @escaping @Sendable (Int) async throws -> SubsonicPage<Item>
    ) async -> [Result<SubsonicPage<Item>, any Error>] {
        await withTaskGroup(of: (Int, Result<SubsonicPage<Item>, any Error>).self) { group in
            for index in 0..<count {
                group.addTask {
                    do {
                        return (index, .success(try await load(offset + index * pageSize)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var answers: [Int: Result<SubsonicPage<Item>, any Error>] = [:]
            for await (index, answer) in group { answers[index] = answer }
            return (0..<count).compactMap { answers[$0] }
        }
    }

    /// The songs of these albums, in the albums' order, reading a few albums at a time.
    func songs(ofAlbums ids: [String]) async throws -> [Song] {
        try await withThrowingTaskGroup(of: (Int, [Song]).self) { group in
            var found: [Int: [Song]] = [:]
            for (index, id) in ids.enumerated() {
                if index >= 4, let (position, songs) = try await group.next() { found[position] = songs }
                group.addTask { (index, try await client.getAlbum(id: id).song ?? []) }
            }
            for try await (position, songs) in group { found[position] = songs }
            return Self.unique(ids.indices.flatMap { found[$0] ?? [] })
        }
    }

    func songsForArtist(_ artist: ArtistID3) async throws -> [Song] {
        if !connection.musicFolderIds.isEmpty {
            let selected = try await allSongs()
            return selected.filter { song in
                song.artistId == artist.id || song.artists?.contains { $0.id == artist.id } == true
                    || song.albumArtists?.contains { $0.id == artist.id } == true
            }
        }
        return try await songs(ofAlbums: (artist.album ?? []).map(\.id))
    }

    func otherAlbums(_ album: AlbumID3) async throws -> [AlbumSummary] {
        guard let artistID = album.artistId else { return [] }
        let values = try await client.getArtist(id: artistID).album ?? []
        let selected: Set<String>?
        if connection.musicFolderIds.isEmpty { selected = nil } else { selected = Set(try await allAlbums().map(\.id)) }
        return sortedAlbums(values, sort: .year).filter { $0.id != album.id && (selected?.contains($0.id) ?? true) }
            .prefix(10).map(albumSummary)
    }

    func sortedAlbums(_ albums: [AlbumID3], sort: AlbumSort) -> [AlbumID3] {
        albums.sorted {
            switch sort {
            case .recentlyAdded:
                if $0.created != $1.created { return ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
            case .artist:
                let order = ($0.displayArtist ?? $0.artist ?? "").localizedStandardCompare(
                    $1.displayArtist ?? $1.artist ?? "")
                if order != .orderedSame { return order == .orderedAscending }
            case .year:
                let left = $0.year ?? $0.releaseDate?.year ?? 0
                let right = $1.year ?? $1.releaseDate?.year ?? 0
                if left != right { return left > right }
            case .mostPlayed:
                if ($0.playCount ?? 0) != ($1.playCount ?? 0) { return ($0.playCount ?? 0) > ($1.playCount ?? 0) }
            case .title: break
            }
            return Self.albumTitleOrder($0, $1)
        }
    }

    static func wasPlayed(_ album: AlbumID3) -> Bool { (album.playCount ?? 0) > 0 }

    static func genres(_ values: [ItemGenre]?, fallback: String?) -> [String] {
        let names = (values ?? []).map(\.name).compactMap(nonempty)
        return names.isEmpty ? nonempty(fallback).map { [$0] } ?? [] : names
    }

    static func artistOrder(_ lhs: ArtistID3, _ rhs: ArtistID3) -> Bool {
        let order = (lhs.sortName ?? lhs.name).localizedStandardCompare(rhs.sortName ?? rhs.name)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    static func albumTitleOrder(_ lhs: AlbumID3, _ rhs: AlbumID3) -> Bool {
        let order = (lhs.sortName ?? lhs.name).localizedStandardCompare(rhs.sortName ?? rhs.name)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    static func albumSongOrder(_ lhs: Song, _ rhs: Song) -> Bool {
        (lhs.discNumber ?? 1, lhs.track ?? 0, lhs.id) < (rhs.discNumber ?? 1, rhs.track ?? 0, rhs.id)
    }

    static func songOrder(_ lhs: Song, _ rhs: Song, sort: SongSort) -> Bool {
        switch sort {
        case .artist:
            let order = (lhs.displayArtist ?? lhs.artist ?? "").localizedStandardCompare(
                rhs.displayArtist ?? rhs.artist ?? "")
            if order != .orderedSame { return order == .orderedAscending }
        case .album:
            let order = (lhs.album ?? "").localizedStandardCompare(rhs.album ?? "")
            if order != .orderedSame { return order == .orderedAscending }
            if lhs.discNumber != rhs.discNumber || lhs.track != rhs.track { return albumSongOrder(lhs, rhs) }
        case .recentlyAdded:
            if lhs.created != rhs.created { return (lhs.created ?? .distantPast) > (rhs.created ?? .distantPast) }
        case .mostPlayed:
            if (lhs.playCount ?? 0) != (rhs.playCount ?? 0) { return (lhs.playCount ?? 0) > (rhs.playCount ?? 0) }
        case .title: break
        }
        let order = (lhs.sortName ?? lhs.title).localizedStandardCompare(rhs.sortName ?? rhs.title)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    private static func emptySearchUnavailable(_ error: any Error) -> Bool {
        if isUnavailable(error) { return true }
        guard let error = error as? SwiftSonicError, case .api(let detail) = error else { return false }
        return detail.code == .generic || detail.code == .missingParameter
    }
}
