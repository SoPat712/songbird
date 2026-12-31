import Foundation
import LyricsKit
import SongbirdModels
import SubsonicAPI

extension SubsonicLibrary {
    /// Searches native ID3 artists, albums and songs, merging their separate result groups, and the names of the
    /// playlists, which the server's own search leaves out.
    public func search(
        _ term: String, limit: Int = 40, libraryOnly: Bool, session: URLSession
    ) async throws -> SearchResults {
        // The keyboard types curly quotes.
        guard limit > 0, let query = Self.nonempty(JellyfinLibrary.searchableTerm(term)) else {
            return SearchResults(top: nil, merged: [])
        }
        try await prepare()
        let searchClient = connection.client(for: session)
        async let namedPlaylists = try? playlists(named: query, client: searchClient)
        var hits = try await found(query, limit: limit, client: searchClient)
        if hits.isEmpty, query.contains("'") {
            // Navidrome takes either apostrophe for the other; a server that compares letter by letter only finds a
            // song tagged with the curly one by that.
            hits = try await found(
                query.replacingOccurrences(of: "'", with: "\u{2019}"), limit: limit, client: searchClient)
        }
        hits += (await namedPlaylists ?? []).map { .playlist($0) }
        try Task.checkCancellation()
        // Each kind keeps its own share. The server also finds songs by their artist, so a band's name found its
        // songs first, and cutting the list as a whole left the band itself and its albums out.
        let ordered = Self.unique(hits).enumerated().map { offset, hit in
            (hit: hit, rank: Self.searchRank(hit, query: query), offset: offset)
        }.sorted {
            ($0.rank.match, $0.rank.kind, $0.offset) < ($1.rank.match, $1.rank.kind, $1.offset)
        }.map(\.hit)
        return SearchResults(top: ordered.first, merged: ordered)
    }

    /// What the server finds for one spelling, in every music folder the listener chose.
    private func found(_ query: String, limit: Int, client: SwiftSonicClient) async throws -> [SearchHit] {
        var hits: [SearchHit] = []
        for folder in connection.folderScopes {
            let result = try await client.search3(
                query, artistCount: min(500, limit), albumCount: min(500, limit),
                songCount: min(500, limit), musicFolderId: folder
            )
            hits += (result.song ?? []).map { .song(libraryTrack($0)) }
            hits += (result.album ?? []).map { .album(albumSummary($0)) }
            hits += (result.artist ?? []).map { .artist(artistSummary($0)) }
        }
        return hits
    }

    /// Returns a page of starred songs with their exact total.
    public func favoriteSongs(startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int) {
        try validatePage(startIndex: startIndex, limit: limit)
        let saved = try await starredItems().compactMap { value -> LibraryTrack? in
            guard case .song(var song) = value.hit else { return nil }
            song.isFavorite = true
            return song
        }
        return (try page(saved, startIndex: startIndex, limit: limit), saved.count)
    }

    /// Returns stars across songs, albums and artists, ordered by the date they were saved.
    public func savedItemsPage(
        startIndex: Int, limit: Int
    ) async throws -> (items: [SearchHit], total: Int, nextStartIndex: Int) {
        try validatePage(startIndex: startIndex, limit: limit)
        let values = try await starredItems()
        let items = try page(values, startIndex: startIndex, limit: limit).map(\.hit)
        return (items, values.count, min(startIndex, values.count) + items.count)
    }

    /// Returns the most recently starred native records.
    public func recentlySaved(limit: Int = .max) async throws -> [SearchHit] {
        guard limit > 0 else { return [] }
        return try await starredItems().prefix(limit).map(\.hit)
    }

    /// Maps favorites to the correct song, album or artist star parameters.
    public func setFavorite(_ isFavorite: Bool, itemId: String, kind: MusicItemKind) async throws {
        guard kind != .playlist else { throw SubsonicLibraryError.unsupportedOperation }
        try await prepare()
        let songs = kind == .song ? [itemId] : []
        let albums = kind == .album ? [itemId] : []
        let artists = kind == .artist ? [itemId] : []
        if isFavorite {
            try await writingClient.star(songIds: songs, albumIds: albums, artistIds: artists)
        } else {
            try await writingClient.unstar(songIds: songs, albumIds: albums, artistIds: artists)
        }
        await state.setStarred(isFavorite ? .now : nil, id: itemId, kind: kind)
    }

    /// Returns songs like the given one, from the first of three places that has any: songs that sound like it, where
    /// the server compares that; what goes with its artist; other songs of its genre. Without the last, a radio could
    /// end with the song it began with.
    public func similarTracks(to itemId: String, limit: Int = 20) async throws -> [PlayableTrack] {
        guard limit > 0 else { return [] }
        try await prepare()
        guard capabilities.similarTracks else { return [] }
        // One more than asked for, since the seed may be among them.
        let count = limit < 500 ? limit + 1 : 500
        var songs = try await songsSounding(like: itemId, count: count)
        if songs.isEmpty {
            let song = try await client.getSong(id: itemId)
            state.remember(song)
            songs = try await songsGoingWithArtist(of: song, count: count)
            if songs.isEmpty { songs = try await songsOfGenre(of: song, count: count) }
        }
        return Self.unique(songs).filter { $0.id != itemId }.prefix(limit).map { libraryTrack($0).track }
    }

    /// Nothing from a server that doesn't compare how songs sound, and none while its plugin fails or hasn't got to the
    /// song yet: the other places are asked then.
    private func songsSounding(like itemId: String, count: Int) async throws -> [Song] {
        guard SubsonicConnection.supports("sonicSimilarity", in: connection.serverCapabilities) else { return [] }
        do {
            let matches = try await client.getSonicSimilarTracks(id: itemId, count: count)
            // 1 is the same recording, such as the song on another album.
            let others = matches.filter { ($0.similarity ?? 0) < 1 && $0.entry.id != itemId }.map(\.entry)
            return try await inChosenFolders(others)
        } catch let error as SwiftSonicError where !error.isAuthenticationFailure {
            try Task.checkCancellation()
            return []
        }
    }

    /// The Subsonic endpoint takes an artist's ID. The server gets the songs from an outside service, which may be off
    /// or not know the artist.
    private func songsGoingWithArtist(of song: Song, count: Int) async throws -> [Song] {
        guard let artistID = song.artistId ?? song.artists?.first?.id else { return [] }
        do {
            return try await inChosenFolders(client.getSimilarSongs2(id: artistID, count: count))
                .filter { $0.id != song.id }
        } catch let error as SwiftSonicError where error.isDefiniteAnswer && !error.isAuthenticationFailure {
            try Task.checkCancellation()
            return []
        }
    }

    private func songsOfGenre(of song: Song, count: Int) async throws -> [Song] {
        guard let genre = Self.genres(song.genres, fallback: song.genre).first else { return [] }
        var songs: [Song] = []
        for folder in connection.folderScopes {
            songs += try await client.getRandomSongs(size: count, genre: genre, musicFolderId: folder)
        }
        return connection.folderScopes.count > 1 ? songs.shuffled() : songs
    }

    /// Similar songs come from the whole server; only those of the music folders the listener chose stay.
    private func inChosenFolders(_ songs: [Song]) async throws -> [Song] {
        guard !songs.isEmpty, !connection.musicFolderIds.isEmpty else { return songs }
        let allowed = Set(try await allSongs().map(\.id))
        return songs.filter { allowed.contains($0.id) }
    }

    /// Returns recently played albums when the server also supplies their actual playback dates.
    public func homeJumpBackIn() async throws -> [JumpBackInItem] {
        try await prepare()
        guard capabilities.jumpBackIn else { return [] }
        do {
            var values: [AlbumID3] = []
            for folder in connection.folderScopes {
                values += try await client.getAlbumList2(type: .recent, size: 12, musicFolderId: folder)
            }
            return Self.unique(values).compactMap { album -> JumpBackInItem? in
                // A library addition date is not a playback date, and must not masquerade as one.
                guard let played = album.played?.known else { return nil }
                return .album(albumSummary(album), playedAt: played)
            }.sorted { $0.playedAt > $1.playedAt }.prefix(12).map { $0 }
        } catch  where Self.isUnavailable(error) {
            return []
        }
    }

    /// Returns the newest albums.
    public func homeNewestAlbums() async throws -> [AlbumSummary] {
        try await prepare()
        guard capabilities.albumLists else { return [] }
        return try await albums(listed: .newest).map(albumSummary)
    }

    /// Returns the most played albums.
    public func homeMostPlayedAlbums() async throws -> [AlbumSummary] {
        try await prepare()
        guard capabilities.albumLists else { return [] }
        // Servers fill this list with albums nobody has played.
        return try await albums(listed: .frequent).filter(Self.wasPlayed).map(albumSummary)
    }

    /// One of the server's own album lists. Lists of several folders are merged in the order the list has.
    private func albums(listed type: AlbumListType) async throws -> [AlbumID3] {
        do {
            var values: [AlbumID3] = []
            for folder in connection.folderScopes {
                values += try await client.getAlbumList2(type: type, size: 12, musicFolderId: folder)
            }
            values = Self.unique(values)
            if connection.folderScopes.count > 1 {
                values.sort {
                    type == .frequent
                        ? ($0.playCount ?? 0) > ($1.playCount ?? 0)
                        : ($0.created ?? .distantPast) > ($1.created ?? .distantPast)
                }
            }
            return Array(values.prefix(12))
        } catch  where Self.isUnavailable(error) {
            return []
        }
    }

    /// Counts the favorites, and works out the rest from the list of all albums: Subsonic neither counts songs nor
    /// lists the ones played longest ago. That list takes a request for each 500 albums, so `known` stands until the
    /// server has scanned its library again, or for a day. Without word of its scans it stands ten minutes.
    public func homePlayNow(known: HomePlayNow?, now: Date) async throws -> HomePlayNow {
        try await prepare()
        async let starred = favoriteSongs(startIndex: 0, limit: 1)
        let mark = await libraryMark()
        var answer: HomePlayNow
        if let known, let catalog = known.catalog, catalog.mark == mark,
            now.timeIntervalSince(catalog.readAt) < (mark == nil ? 600 : 24 * 60 * 60)
        {
            answer = known
        } else {
            answer = playNow(from: try await allAlbums(), now: now)
            answer.catalog = .init(mark: mark, readAt: now)
        }
        do {
            let favorites = try await starred
            answer.favorites =
                favorites.total > 0
                ? .init(count: favorites.total, artworkURL: favorites.songs.first?.track.artworkURL) : nil
        } catch  where Self.isUnavailable(error) {
            answer.favorites = nil
        }
        return answer
    }

    private func playNow(from albums: [AlbumID3], now: Date) -> HomePlayNow {
        let songs = albums.reduce(0) { $0 + max(0, $1.songCount) }
        let cutoff = now.addingTimeInterval(-HomePlayNow.notHeardAfter)
        let notHeard = albums.compactMap { album in
            album.played?.known.flatMap { $0 < cutoff ? (album: album, playedAt: $0) : nil }
        }.sorted { $0.playedAt < $1.playedAt }.prefix(20).map(\.album)
        return HomePlayNow(
            // Albums that don't say how many songs they have leave the total unknown.
            songTotal: songs > 0 || albums.isEmpty ? songs : nil,
            notHeardLately: notHeard.isEmpty
                ? nil
                : .init(
                    albumIDs: notHeard.map(\.id),
                    artworkURL: notHeard.lazy.compactMap { albumSummary($0).artworkURL }.first)
        )
    }

    /// Reads the card's albums and keeps the songs that were played, and not lately.
    public func songsNotHeardLately(_ found: HomePlayNow.NotHeard, now: Date) async throws -> [PlayableTrack] {
        try await prepare()
        let cutoff = now.addingTimeInterval(-HomePlayNow.notHeardAfter)
        return try await songs(ofAlbums: found.albumIDs).compactMap { song in
            song.played?.known.flatMap { $0 < cutoff ? (song: song, playedAt: $0) : nil }
        }.sorted { $0.playedAt < $1.playedAt }.map { libraryTrack($0.song).track }
    }

    /// The songs of several albums, each read from its album.
    public func albumSongs(ids: [String]) async throws -> [LibraryTrack] {
        try await prepare()
        return try await songs(ofAlbums: ids).map { libraryTrack($0) }
    }

    /// Discovers features before loading supported Home shelves independently.
    public func homeSections(now: Date) async -> HomeSectionResults {
        guard (try? await connection.loadCapabilities()) != nil else {
            return HomeSectionResults(madeForYou: nil, jumpBackIn: nil, recentlyPlayed: nil)
        }
        let jump = capabilities.jumpBackIn ? try? await homeJumpBackIn() : nil
        return HomeSectionResults(madeForYou: nil, jumpBackIn: jump, recentlyPlayed: nil)
    }

    /// Loads the available Home shelves after feature discovery.
    public func home(now: Date) async throws -> HomeFeed {
        try await prepare()
        let jump = capabilities.jumpBackIn ? try await homeJumpBackIn() : []
        return HomeFeed(madeForYou: [], jumpBackIn: jump, recentlyPlayed: [])
    }

    /// Loads recently played albums for widget snapshots, leaving the unsupported song shelf empty.
    public func widgetRecentSections() async throws -> (jumpBackIn: [JumpBackInItem], recentlyPlayed: [RecentPlay]) {
        try await prepare()
        let jump = capabilities.jumpBackIn ? try await homeJumpBackIn() : []
        return (jump, [])
    }

    /// Returns no generated mixes because random and frequent album lists are not listening mixes.
    public func homeMixes(now: Date) async throws -> [Mix] { [] }

    /// Returns no song-history shelf because Subsonic has no ordered song playback-history endpoint.
    public func homeRecentPlays() async throws -> [RecentPlay] { [] }

    /// Loads structured lyrics first, then falls back to the legacy artist/title lookup.
    public func lyrics(itemId: String, allstarrRich: Bool) async throws -> LyricsKit.Lyrics? {
        try await prepare()
        if SubsonicConnection.mayHaveSongLyrics(connection.serverCapabilities) {
            do {
                let sets = try await client.getLyricsBySongId(id: itemId).structuredLyrics
                let populated = sets.filter { $0.line.contains { Self.nonempty($0.value) != nil } }
                if let lyrics = populated.first(where: { $0.synced && $0.line.contains { $0.start != nil } })
                    ?? populated.first
                {
                    return Self.structuredLyrics(lyrics)
                }
            } catch  where Self.isUnavailable(error) {}
        }
        try Task.checkCancellation()
        let song: Song
        if let known = state.song(id: itemId) {
            song = known
        } else {
            song = try await client.getSong(id: itemId)
            state.remember(song)
        }
        do {
            guard let text = try await client.getLyrics(artist: song.artist, title: song.title)?.value,
                Self.nonempty(text) != nil
            else { return nil }
            let lyrics = LyricsParser.lrc(text, sourceName: "your server")
            return lyrics.lines.contains { Self.nonempty($0.text) != nil } ? lyrics : nil
        } catch  where Self.isUnavailable(error) {
            return nil
        }
    }
}

extension SubsonicLibrary {
    fileprivate func starredItems() async throws -> [(hit: SearchHit, date: Date?)] {
        try await prepare()
        var values: [(hit: SearchHit, date: Date?)] = []
        for folder in connection.folderScopes {
            let stars = try await client.getStarred2(musicFolderId: folder)
            values += (stars.song ?? []).map { song in
                var mapped = libraryTrack(song)
                mapped.isFavorite = true
                return (.song(mapped), song.starred)
            }
            values += (stars.album ?? []).map { (.album(albumSummary($0)), $0.starred) }
            values += (stars.artist ?? []).map { (.artist(artistSummary($0)), $0.starred) }
        }
        var seen: Set<String> = []
        return values.filter { seen.insert($0.hit.id).inserted }.sorted {
            let left = $0.date ?? .distantPast
            let right = $1.date ?? .distantPast
            return left != right ? left > right : $0.hit.id < $1.hit.id
        }
    }

    fileprivate func playlists(named query: String, client: SwiftSonicClient) async throws -> [PlaylistSummary] {
        try await client.getPlaylists().filter {
            !connection.hiddenPlaylistIds.contains($0.id)
                && JellyfinLibrary.searchableTerm($0.name)
                    .range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }.map(playlistSummary)
    }

    /// How well a result's own name matches, then its kind: the order the other servers' results come in.
    fileprivate static func searchRank(_ hit: SearchHit, query: String) -> (match: Int, kind: Int) {
        let kind =
            switch hit {
            case .artist: 0
            case .album: 1
            case .song: 2
            case .playlist: 3
            }
        return (SearchNameMatch.tier(of: hit, term: query), kind)
    }

    fileprivate static func structuredLyrics(_ value: StructuredLyrics) -> LyricsKit.Lyrics {
        let timed = value.synced && value.line.contains { $0.start != nil }
        var lines = value.line.enumerated().map { index, line in
            LyricLine(
                id: index,
                start: timed ? line.start.map { max(0, (Double($0) - Double(value.offset)) / 1_000) } : nil,
                end: nil, text: line.value
            )
        }
        if timed {
            lines.sort { ($0.start ?? .infinity, $0.id) < ($1.start ?? .infinity, $1.id) }
            for index in lines.indices {
                guard let start = lines[index].start else { continue }
                lines[index].end = lines.dropFirst(index + 1).compactMap(\.start).first { $0 > start }
            }
        }
        return LyricsKit.Lyrics(timing: timed ? .line : .plain, lines: lines, sourceName: "your server")
    }
}
