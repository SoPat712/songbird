import Foundation
import JellyfinAPI
import SongbirdModels

extension JellyfinLibrary {
    /// The songs played most. Home asks for its mixes and its most played albums side by side, and both are made from
    /// this one list.
    func mostPlayedItems() async throws -> [Components.Schemas.BaseItemDto] {
        try await reads.value(
            scope: readScope, operation: "most played songs", arguments: connection.musicLibraryIds
        ) { [self] in
            // Four times one mix's 50-song cap leaves candidates for both of its listening windows.
            try await discoverPlayedItems(sort: .playCount, limit: 200)
        }
    }

    /// The albums added last and the ones played most. Without the second list the first still shows.
    public func homeAlbums() async throws -> HomeAlbums {
        async let newest = albums(sort: .recentlyAdded, startIndex: 0, limit: 12).albums
        async let played = try? mostPlayedItems()
        return HomeAlbums(
            recentlyAdded: try await newest, mostPlayed: mostPlayedAlbums(in: await played ?? [], limit: 12))
    }

    /// Jellyfin counts plays for songs only, so an album's are those of its songs added up.
    private func mostPlayedAlbums(in songs: [Components.Schemas.BaseItemDto], limit: Int) -> [AlbumSummary] {
        var albums: [(summary: AlbumSummary, plays: Int)] = []
        var places: [String: Int] = [:]
        for song in songs {
            guard let id = song.albumId, !id.isEmpty, let title = song.album, !title.isEmpty else { continue }
            let plays = song.userData?.value1.playCount.map(Int.init) ?? 0
            if let place = places[id] {
                albums[place].plays += plays
            } else {
                places[id] = albums.count
                let summary = AlbumSummary(
                    id: id, title: title, artist: song.albumArtist ?? song.albumArtists?.first?.name ?? "",
                    artworkURL: artworkURL(itemId: id, tag: song.albumPrimaryImageTag))
                albums.append((summary, plays))
            }
        }
        // Albums with as many plays as each other stay in the order of their best song.
        return albums.enumerated().sorted {
            $0.element.plays != $1.element.plays
                ? $0.element.plays > $1.element.plays : $0.offset < $1.offset
        }.prefix(limit).map(\.element.summary)
    }

    /// Three small questions: how many songs there are, how many favorites, and the songs played longest ago.
    public func homePlayNow(known: HomePlayNow?, now: Date) async throws -> HomePlayNow {
        async let total = landingCount(of: .audio)
        async let favorites = try? favoriteSongs(startIndex: 0, limit: 1)
        async let notHeard = try? songsLastPlayed(before: now.addingTimeInterval(-HomePlayNow.notHeardAfter), limit: 50)
        let answers = await (favorites, notHeard)
        return HomePlayNow(
            songTotal: try await total,
            favorites: answers.0.flatMap { favorites in
                favorites.total > 0
                    ? .init(count: favorites.total, artworkURL: favorites.songs.first?.track.artworkURL) : nil
            },
            notHeardLately: answers.1.flatMap { songs in
                songs.isEmpty ? nil : .init(songs: songs, artworkURL: songs.lazy.compactMap(\.artworkURL).first)
            }
        )
    }

    private func songsLastPlayed(before cutoff: Date, limit: Int) async throws -> [PlayableTrack] {
        var songs: [PlayableTrack] = []
        // Songs that were only marked as played have no date, and the server lists them before all the others.
        for page in 0..<4 {
            let items = try await discoverPlayedItems(
                sort: .datePlayed, order: .ascending, limit: Int32(limit), startIndex: Int32(page * limit))
            for item in items {
                guard let playedAt = item.userData?.value1.lastPlayedDate?.known else { continue }
                guard playedAt < cutoff else { return songs }
                songs.append(try playableTrack(from: item))
                if songs.count == limit { return songs }
            }
            if items.count < limit { break }
        }
        return songs
    }

    /// The songs of several albums from one request.
    public func albumSongs(ids: [String]) async throws -> [LibraryTrack] {
        guard !ids.isEmpty else { return [] }
        var query = collectionQuery(type: .audio)
        query.albumIds = ids
        query.fields = [.mediaSources]
        query.enableUserData = true
        query.sortBy = [.album, .parentIndexNumber, .indexNumber]
        query.sortOrder = [.ascending]
        query.limit = 500
        let songs = try (try await musicLibraryItems(query).items ?? []).map { try collectionTrack(from: $0) }
        let byAlbum = Dictionary(grouping: songs) { $0.track.albumId ?? "" }
        return ids.flatMap { byAlbum[$0] ?? [] }
    }
}
