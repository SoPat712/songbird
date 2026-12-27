import Foundation
import JellyfinAPI
import SongbirdModels

/// Independently loaded Home sections; nil marks a failed section, while an empty array is a success.
public struct HomeSectionResults: Sendable {
    /// The listener's generated mixes, when available.
    public let madeForYou: [Mix]?
    /// Recently played collections and artists, when available.
    public let jumpBackIn: [JumpBackInItem]?
    /// Recent songs, when available.
    public let recentlyPlayed: [RecentPlay]?

    /// Creates independently loaded shelves, leaving failed or unsupported sections unset.
    public init(madeForYou: [Mix]?, jumpBackIn: [JumpBackInItem]?, recentlyPlayed: [RecentPlay]?) {
        self.madeForYou = madeForYou
        self.jumpBackIn = jumpBackIn
        self.recentlyPlayed = recentlyPlayed
    }

    /// Whether any section loaded, including sections with no items yet.
    public var hasLoadedSection: Bool {
        madeForYou != nil || jumpBackIn != nil || recentlyPlayed != nil
    }
}

extension JellyfinLibrary {
    /// The year a release date names, for an item whose only date is a year-only tag; none for Jellyfin's year 1.
    static func releaseYear(_ date: Date?) -> Int? {
        guard let day = date.map(releaseDay) else { return nil }
        let year = gregorianGMT.component(.year, from: day)
        return year >= 1000 ? year : nil
    }

    /// A release date worth showing as a day, at midnight UTC. Servers store "unknown" as year 1, and a tag with
    /// only a year as January 1 of it ("Released Jan 1, 2025" for a song out in March); both leave the year alone.
    static func releaseDate(_ date: Date?) -> Date? {
        guard let day = date.map(releaseDay) else { return nil }
        let parts = gregorianGMT.dateComponents([.year, .month, .day], from: day)
        guard let year = parts.year, year >= 1000 else { return nil }
        return parts.month == 1 && parts.day == 1 ? nil : day
    }

    /// A release date is a day, but Jellyfin sends a moment: that day's midnight, in UTC or in the server's own time
    /// zone (05:00Z from New York, 23:00Z the evening before from Berlin). Whichever it was, thirteen hours later it
    /// is that day in UTC, from Hawaii to New Zealand.
    private static func releaseDay(_ date: Date) -> Date {
        let day: TimeInterval = 86_400
        return Date(timeIntervalSince1970: ((date.timeIntervalSince1970 + 13 * 3_600) / day).rounded(.down) * day)
    }

    private static let gregorianGMT: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// Loads Home sections independently so an unavailable request cannot discard another section.
    public func homeSections(now: Date = .now) async -> HomeSectionResults {
        async let mixes = try? homeMixes(now: now)
        async let jump = try? homeJumpBackIn()
        async let recent = try? homeRecentPlays()
        return await HomeSectionResults(madeForYou: mixes, jumpBackIn: jump, recentlyPlayed: recent)
    }

    /// Home's server sections: Made for you (Heavy Rotation, Long Lost), Jump back in, Recently played.
    public func home(now: Date = .now) async throws -> HomeFeed {
        async let mixes = homeMixes(now: now)
        async let jump = homeJumpBackIn()
        async let recent = homeRecentPlays()
        return try await HomeFeed(madeForYou: mixes, jumpBackIn: jump, recentlyPlayed: recent)
    }

    /// Loads generated Home mixes independently, using a bounded set of the listener's most-played songs.
    public func homeMixes(now: Date = .now) async throws -> [Mix] {
        // Four times one mix's 50-song cap leaves candidates for both listening windows.
        let items = try await discoverPlayedItems(sort: .playCount, limit: 200)
        return try discoverMixes(from: items, now: now)
    }

    /// Loads recent collections, falling back to Jellyfin when allstarr supplies no collection contexts.
    public func homeJumpBackIn(
        history: [AllstarrPlay]? = nil, mixes: [AllstarrMix] = []
    ) async throws -> [JumpBackInItem] {
        if let history, history.contains(where: { $0.context != nil }) {
            return try await discoverHistoryJumpBackIn(from: history, mixes: mixes)
        }
        let items = try await discoverPlayedItems(sort: .datePlayed, limit: 50)
        return try await discoverJumpBackIn(from: items)
    }

    /// Loads both history shelves from one request, falling back to Jellyfin for this load if history fails.
    public func homeListeningHistory(
        _ history: AllstarrHistory, service: AllstarrService? = nil
    ) async -> HomeSectionResults {
        let plays = try? await history.recentPlays().plays
        guard !Task.isCancelled else {
            return HomeSectionResults(madeForYou: nil, jumpBackIn: nil, recentlyPlayed: nil)
        }
        let mixes: [AllstarrMix]
        if plays?.contains(where: { $0.context?.kind == .mix }) == true, let service {
            mixes = (try? await service.mixes()) ?? []
        } else {
            mixes = []
        }
        async let jump = try? homeJumpBackIn(history: plays, mixes: mixes)
        async let recent = try? homeRecentPlays(history: plays)
        return await HomeSectionResults(madeForYou: nil, jumpBackIn: jump, recentlyPlayed: recent)
    }

    /// Loads up to ten distinct recent songs, using allstarr plays when supplied.
    public func homeRecentPlays(history: [AllstarrPlay]? = nil) async throws -> [RecentPlay] {
        if let history {
            var seen: Set<String> = []
            return history.sorted { $0.playedAt > $1.playedAt }.compactMap(recentPlay)
                .filter { seen.insert($0.id).inserted }.prefix(10).map { $0 }
        }
        let items = try await discoverPlayedItems(sort: .datePlayed, limit: 10)
        return try discoverDatedPlays(items).prefix(10).map {
            RecentPlay(song: try discoverLibraryTrack(from: $0.item), playedAt: $0.playedAt)
        }
    }

    /// One of allstarr's plays as a song of the app's; nil for a song that can't be found any more.
    private func recentPlay(_ play: AllstarrPlay) -> RecentPlay? {
        guard let id = play.itemId, !id.isEmpty else { return nil }
        // A library song's cover is asked from the library itself. The address a play carries is found by
        // the song's name, which is meant for a song from a service: for a library song it found another
        // picture ("Black Hole") or nothing at all, and an address that loads nothing shows the placeholder
        // ("The Line"). Song Details and the player ask the library the same way.
        let ownCover = try? connection.url(
            path: ["Items", play.albumId ?? id, "Images", "Primary"],
            query: [
                URLQueryItem(name: "fillWidth", value: "600"), URLQueryItem(name: "quality", value: "90"),
            ]
        )
        let isStreamed = play.isExternal || id.hasPrefix("ext-")
        let track = PlayableTrack(
            id: id, title: play.title, artist: play.artist, artistId: play.artistId,
            album: play.album, albumId: play.albumId, duration: play.duration,
            artworkURL: isStreamed ? play.artworkURL ?? ownCover : ownCover ?? play.artworkURL
        )
        return RecentPlay(song: LibraryTrack(track: track), playedAt: play.playedAt)
    }

    private static let playsPerPage = 100

    /// Everything the listener has played, a page at a time: allstarr's history, or the library's songs by the time
    /// each was last played.
    func recentPlaysPage(history: AllstarrHistory?, after cursor: RecentPlaysCursor?) async throws -> RecentPlaysPage {
        if let history {
            var before: String?
            if case .history(let mark)? = cursor { before = mark }
            let answer = try await history.recentPlays(limit: Self.playsPerPage, before: before)
            return RecentPlaysPage(
                plays: answer.plays.compactMap(recentPlay),
                next: answer.plays.isEmpty ? nil : answer.next.map { .history($0) }, kind: .history)
        }
        var start = 0
        if case .songs(let count)? = cursor { start = count }
        let items = try await discoverPlayedItems(
            sort: .datePlayed, limit: Int32(Self.playsPerPage), startIndex: Int32(start))
        let plays = try discoverDatedPlays(items).map {
            RecentPlay(song: try discoverLibraryTrack(from: $0.item), playedAt: $0.playedAt)
        }
        return RecentPlaysPage(
            plays: plays, next: items.count < Self.playsPerPage ? nil : .songs(start + items.count), kind: .songs)
    }

    /// Songs, albums, artists and playlists matching `term`, merged by relevance.
    /// `libraryOnly` asks capable allstarr servers to omit services; `session` supplies that scoped request's transport.
    public func search(
        _ term: String, limit: Int = 40, libraryOnly: Bool = false, session: URLSession = .api
    ) async throws -> SearchResults {
        if libraryOnly, connection.isAllstarr {
            let scoped = JellyfinLibrary(
                connection: connection,
                transport: AllstarrLibrarySearchTransport(connection: connection, session: session)
            )
            return try await scoped.mergedSearch(term, limit: limit, asksEachKind: true)
        }
        // allstarr adds its services' results to every search asked this way, so it is asked once.
        return try await mergedSearch(term, limit: limit, asksEachKind: !connection.isAllstarr)
    }

    private func mergedSearch(_ term: String, limit: Int, asksEachKind: Bool) async throws -> SearchResults {
        let term = Self.searchableTerm(term)
        guard !term.isEmpty else { return SearchResults(top: nil, merged: []) }
        guard limit > 0, Int32(exactly: limit) != nil else {
            throw JellyfinDiscoverError.invalidLimit
        }
        // The server matches characters literally: a curly apostrophe from the keyboard found nothing, and titles
        // are written both ways ("That's", "Thats"), so a term with an apostrophe also searches without it.
        let variants = Self.searchVariants(of: term)
        let found = try await withThrowingTaskGroup(of: (Int, [Components.Schemas.BaseItemDto]).self) { group in
            for (index, variant) in variants.enumerated() {
                group.addTask {
                    (index, try await self.searchItems(variant, limit: limit, asksEachKind: asksEachKind))
                }
            }
            var results: [Int: [Components.Schemas.BaseItemDto]] = [:]
            for try await (index, items) in group { results[index] = items }
            return variants.indices.flatMap { results[$0] ?? [] }
        }
        let related =
            asksEachKind && !connection.isAllstarr ? await relatedItems(to: term, found: found, limit: limit) : ([], [])
        var seen = Set<String>()
        let items = (found + related.0).filter { item in item.id.map { seen.insert($0).inserted } ?? true }
        return try rankedSearch(items, variants: variants + related.1, limit: limit)
    }

    /// What the words say beyond one name, with the titles it was found by. The server compares them with each item's
    /// own name only: an artist's name brought up the artist without a song of theirs, and a song typed with its artist
    /// ("humble kendrick lamar") nothing at all. The search has its answer already, so a failure here adds nothing.
    private func relatedItems(
        to term: String, found: [Components.Schemas.BaseItemDto], limit: Int
    ) async -> ([Components.Schemas.BaseItemDto], [String]) {
        let artists = found.filter {
            $0._type?.value1 == .musicArtist && Self.discoverMatchTier(name: $0.name ?? "", term: term) == 0
        }.compactMap(\.id)
        if !artists.isEmpty { return (await music(byArtists: Array(artists.prefix(2)), limit: limit), []) }
        guard found.isEmpty else { return ([], []) }
        return await itemsTitledWithTheirArtist(term)
    }

    private func music(byArtists ids: [String], limit: Int) async -> [Components.Schemas.BaseItemDto] {
        var songs = discoverQuery()
        songs.includeItemTypes = [.audio]
        songs.artistIds = ids
        songs.fields = [.mediaSources]
        songs.sortBy = [.playCount, .sortName]
        songs.sortOrder = [.descending, .ascending]
        songs.limit = Int32(exactly: limit)
        var albums = discoverQuery()
        albums.includeItemTypes = [.musicAlbum]
        albums.albumArtistIds = ids
        albums.fields = [.childCount]
        albums.sortBy = [.premiereDate, .productionYear]
        albums.sortOrder = [.descending]
        albums.limit = Int32(exactly: limit)
        async let songItems = try? musicLibraryItemsInTurn(songs)
        async let albumItems = try? musicLibraryItemsInTurn(albums)
        return (await albumItems ?? []) + (await songItems ?? [])
    }

    /// Takes the words apart at every place, asks for the one side as a title and keeps what the other side credits.
    private func itemsTitledWithTheirArtist(_ term: String) async -> ([Components.Schemas.BaseItemDto], [String]) {
        let words = term.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (2...6).contains(words.count) else { return ([], []) }
        let parts = (1..<words.count).flatMap { at in
            [(title: words[..<at], artist: words[at...]), (title: words[at...], artist: words[..<at])]
        }
        // The longest title says the most: "the" of "the hills the weeknd" is in half of the library.
        .sorted { $0.title.count > $1.title.count }
        return await withTaskGroup(of: (Int, [Components.Schemas.BaseItemDto]).self) { group in
            for (index, part) in parts.enumerated() {
                group.addTask {
                    var query = self.discoverQuery()
                    query.searchTerm = part.title.joined(separator: " ")
                    query.includeItemTypes = [.audio, .musicAlbum]
                    query.fields = [.mediaSources, .childCount]
                    query.limit = 100
                    let items = (try? await self.musicLibraryItemsInTurn(query)) ?? []
                    return (index, items.filter { Self.credits(part.artist, on: $0) })
                }
            }
            var results: [Int: [Components.Schemas.BaseItemDto]] = [:]
            for await (index, items) in group where !items.isEmpty { results[index] = items }
            guard let first = results.keys.min() else { return ([], []) }
            return (results[first] ?? [], [parts[first].title.joined(separator: " ")])
        }
    }

    /// Whether every word is the start of one in the names credited on the item.
    private static func credits(_ words: ArraySlice<String>, on item: Components.Schemas.BaseItemDto) -> Bool {
        let joining: Set<String> = ["by", "feat", "featuring", "ft", "with"]
        func parts(_ text: String) -> [String] {
            discoverFolded(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let typed = words.flatMap(parts).filter { !joining.contains($0) }
        let names = ((item.artists ?? []) + [item.albumArtist].compactMap { $0 }).flatMap(parts)
        return !typed.isEmpty && typed.allSatisfy { word in names.contains { $0.hasPrefix(word) } }
    }

    /// Straight quotes for the keyboard's curly ones, trimmed.
    public static func searchableTerm(_ term: String) -> String {
        term.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
    }

    /// The term, and with an apostrophe also the term without it.
    public static func searchVariants(of term: String) -> [String] {
        guard term.contains("'") else { return [term] }
        let bare = term.replacingOccurrences(of: "'", with: "")
        return bare.isEmpty || bare == term ? [term] : [term, bare]
    }

    private func searchItems(
        _ term: String, limit: Int, asksEachKind: Bool
    ) async throws -> [Components.Schemas.BaseItemDto] {
        guard let count = Int32(exactly: limit) else { throw JellyfinDiscoverError.invalidLimit }
        var query = discoverQuery()
        query.searchTerm = term
        query.includeItemTypes = [.audio, .musicAlbum, .musicArtist, .playlist]
        query.fields = [.mediaSources, .childCount, .cumulativeRunTimeTicks]
        query.limit = count
        var items: [Components.Schemas.BaseItemDto]
        if connection.musicLibraryIds.isEmpty {
            items = try await client.getItems(.init(query: query)).ok.body.json.items ?? []
        } else {
            // Playlists live outside music libraries, so they're found apart from the chosen libraries' music,
            // which comes from each library in turn and is ranked below. The playlists Library shows are
            // found, hidden ones too.
            var music = query
            music.includeItemTypes = [.audio, .musicAlbum, .musicArtist]
            var playlists = query
            playlists.includeItemTypes = [.playlist]
            playlists.fields = (query.fields ?? []) + [.etag]
            // allstarr adds its services' results to each library's search; `search` drops the repeats by id.
            async let musicItems = musicLibraryItemsInTurn(music)
            async let playlistResponse = client.getItems(.init(query: playlists))
            let playlistItems = try await playlistResponse.ok.body.json.items ?? []
            items = try await musicItems + filteredPlaylistItems(playlistItems)
        }
        // One list for every kind was cut at its limit: a common word ("love") fills it with songs, and the artists
        // and albums of that name looked as if there were none.
        if asksEachKind, items.count >= limit {
            var artists = query
            artists.includeItemTypes = [.musicArtist]
            var albums = query
            albums.includeItemTypes = [.musicAlbum]
            async let artistItems = musicLibraryItemsInTurn(artists)
            async let albumItems = musicLibraryItemsInTurn(albums)
            items += try await artistItems + albumItems
        }
        return items
    }

    private func rankedSearch(
        _ items: [Components.Schemas.BaseItemDto], variants: [String], limit: Int
    ) throws -> SearchResults {
        let ranked = try items.enumerated().compactMap { index, item -> JellyfinDiscoverSearchHit? in
            let hit: SearchHit
            let kind: Int
            switch item._type?.value1 {
            case .audio:
                hit = .song(try discoverLibraryTrack(from: item))
                kind = 2
            case .musicAlbum:
                hit = .album(try discoverAlbumSummary(from: item))
                kind = 1
            case .musicArtist:
                hit = .artist(try discoverArtistSummary(from: item))
                kind = 0
            case .playlist:
                hit = .playlist(try discoverPlaylistSummary(from: item))
                kind = 3
            default:
                return nil
            }
            return JellyfinDiscoverSearchHit(
                hit: hit,
                tier: variants.map { Self.discoverMatchTier(name: item.name ?? "", term: $0) }.min() ?? Int.max,
                kind: kind,
                playCount: item.userData?.value1.playCount ?? 0,
                index: index
            )
        }.sorted {
            if $0.tier != $1.tier { return $0.tier < $1.tier }
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
            return $0.index < $1.index
        }
        var shown: [Int: Int] = [:]
        let merged = ranked.filter {
            shown[$0.kind, default: 0] += 1
            return shown[$0.kind, default: 0] <= limit
        }.map(\.hit)
        return SearchResults(top: merged.first, merged: merged)
    }

    /// Loads song metadata, file properties and credits in one request.
    public func songDetail(id: String) async throws -> SongDetail {
        guard !id.isEmpty else { throw JellyfinDiscoverError.missingItemId }
        // GetItem returns the full DTO; the generated query only exposes userId, not Fields.
        let response = try await client.getItem(.init(path: .init(itemId: id), query: .init(userId: connection.userId)))
        let item = try response.ok.body.json
        let source = item.mediaSources?.first
        let streams = source?.mediaStreams ?? item.mediaStreams ?? []
        let audio =
            streams.first { $0._type?.value1 == .audio }
            ?? streams.first { $0._type == nil && $0.codec != nil }
        let loudness = item.normalizationGain.flatMap { gain -> SongDetail.Loudness? in
            guard gain.isFinite else { return nil }
            return .gain(gain)
        }
        let isrc = item.providerIds?.additionalProperties.first {
            $0.key.caseInsensitiveCompare("ISRC") == .orderedSame
        }?.value
        let song = try discoverLibraryTrack(from: item)
        // The answer may carry another id than the one asked for (an alias): the asked one finds its cover too.
        if let artwork = song.track.artworkURL { CoverVersions.shared.note(song: id, shows: artwork) }
        return SongDetail(
            song: song,
            albumTitle: item.album,
            year: item.productionYear.map(Int.init) ?? Self.releaseYear(item.premiereDate),
            quality: audioQuality(from: item),
            lastPlayed: item.userData?.value1.lastPlayedDate?.known,
            credits: Self.discoverCredits(from: item.people ?? []),
            genres: item.genres ?? [],
            tags: item.tags ?? [],
            releaseDate: Self.releaseDate(item.premiereDate),
            labels: (item.studios ?? []).compactMap { studio in
                guard let name = studio.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                    return nil
                }
                return name
            },
            trackNumber: item.indexNumber.map(Int.init),
            discNumber: item.parentIndexNumber.map(Int.init),
            duration: item.runTimeTicks.map { Double($0) / 10_000_000 },
            bitrate: source?.bitrate.map(Int.init) ?? audio?.bitRate.map(Int.init),
            fileSize: source?.size,
            channels: audio?.channels.map(Int.init),
            loudness: loudness,
            dateAdded: item.dateCreated?.known,
            isrc: isrc,
            artists: (item.artistItems ?? []).compactMap { artist in
                guard let id = artist.id, let name = artist.name, !name.isEmpty else { return nil }
                return ArtistSummary(id: id, name: name)
            }
        )
    }
}

extension JellyfinLibrary {
    fileprivate func discoverHistoryJumpBackIn(
        from history: [AllstarrPlay], mixes: [AllstarrMix]
    ) async throws -> [JumpBackInItem] {
        var seen: Set<String> = []
        let contexts = history.sorted { $0.playedAt > $1.playedAt }.compactMap {
            play -> (AllstarrPlay, AllstarrPlayContext)? in
            guard var context = play.context, !context.id.isEmpty else { return nil }
            if context.kind == .mix {
                // Jump back in opens playlists; a mix needs the Jellyfin identity it was published under.
                // A play recorded before the move to the current API names the mix in the retired one's spelling.
                guard let playlistId = mixes.first(where: { AllstarrMixID.matches($0.id, context.id) })?.playlistId,
                    !playlistId.isEmpty
                else { return nil }
                context.id = playlistId
            }
            let kind = context.kind == .album ? "album" : "playlist"
            guard seen.insert("\(kind)-\(context.id)").inserted else { return nil }
            return (play, context)
        }.prefix(24)
        guard !contexts.isEmpty else { return [] }
        var query = discoverQuery()
        query.ids = contexts.map { $0.1.id }
        query.includeItemTypes = [.musicAlbum, .playlist]
        query.fields = [.dateCreated, .childCount, .cumulativeRunTimeTicks]
        let summaries: [Components.Schemas.BaseItemDto]
        do {
            let response = try await client.getItems(.init(query: query))
            summaries = try response.ok.body.json.items ?? []
        } catch {
            try Task.checkCancellation()
            // Context names and identities still let the shelf open if metadata enrichment is unavailable.
            summaries = []
        }
        return try contexts.map { play, context in
            let item = summaries.first { $0.id == context.id }
            let artwork = try? connection.url(
                path: ["Items", context.id, "Images", "Primary"],
                query: [
                    URLQueryItem(name: "fillWidth", value: "600"), URLQueryItem(name: "quality", value: "90"),
                ])
            switch context.kind {
            case .album:
                let album =
                    try item.map { try discoverAlbumSummary(from: $0) }
                    ?? AlbumSummary(id: context.id, title: context.name, artist: play.artist, artworkURL: artwork)
                return .album(album, playedAt: play.playedAt)
            case .playlist, .mix:
                var playlist =
                    try item.map { try discoverPlaylistSummary(from: $0) }
                    ?? PlaylistSummary(
                        id: context.id, name: context.name, songCount: 0, duration: 0, artworkURL: artwork)
                if context.kind == .mix { playlist.source = .mix }
                return .playlist(playlist, playedAt: play.playedAt)
            }
        }
    }

    fileprivate func discoverQuery() -> Operations.GetItems.Input.Query {
        var query = Operations.GetItems.Input.Query()
        query.userId = connection.userId
        query.recursive = true
        query.enableUserData = true
        query.enableTotalRecordCount = false
        query.enableImageTypes = [.primary]
        return query
    }

    fileprivate func discoverPlayedItems(
        sort: Components.Schemas.ItemSortBy, limit: Int32?, startIndex: Int32? = nil
    ) async throws -> [Components.Schemas.BaseItemDto] {
        var query = discoverQuery()
        query.includeItemTypes = [.audio]
        query.sortBy = [sort]
        query.sortOrder = [.descending]
        query.filters = [.isPlayed]
        query.limit = limit
        query.startIndex = startIndex
        return try await musicLibraryItems(query).items ?? []
    }

    fileprivate func discoverDatedPlays(_ items: [Components.Schemas.BaseItemDto]) -> [JellyfinDiscoverPlay] {
        items.compactMap { item in
            item.userData?.value1.lastPlayedDate?.known.map { JellyfinDiscoverPlay(item: item, playedAt: $0) }
        }.sorted {
            if $0.playedAt != $1.playedAt { return $0.playedAt > $1.playedAt }
            return ($0.item.id ?? "") < ($1.item.id ?? "")
        }
    }

    fileprivate func discoverMixes(from items: [Components.Schemas.BaseItemDto], now: Date) throws -> [Mix] {
        let ranked = discoverDatedPlays(items).sorted {
            let leftCount = $0.item.userData?.value1.playCount ?? 0
            let rightCount = $1.item.userData?.value1.playCount ?? 0
            if leftCount != rightCount { return leftCount > rightCount }
            if $0.playedAt != $1.playedAt { return $0.playedAt > $1.playedAt }
            return ($0.item.id ?? "") < ($1.item.id ?? "")
        }
        let recentCutoff = now.addingTimeInterval(-30 * 24 * 60 * 60)
        let lostCutoff = now.addingTimeInterval(-120 * 24 * 60 * 60)
        let heavy = Array(ranked.filter { $0.playedAt >= recentCutoff }.prefix(50))
        let lost = Array(
            ranked.filter {
                ($0.item.userData?.value1.playCount ?? 0) >= 3 && $0.playedAt < lostCutoff
            }.prefix(50))
        var mixes: [Mix] = []
        if heavy.count >= 8 {
            mixes.append(
                try discoverMix(
                    id: "heavy-rotation", title: "Heavy Rotation", reason: "Your most played, last 30 days",
                    plays: heavy))
        }
        if lost.count >= 8, let latest = lost.map(\.playedAt).max() {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat =
                calendar.component(.year, from: latest) == calendar.component(.year, from: now) ? "MMMM" : "MMMM yyyy"
            mixes.append(
                try discoverMix(
                    id: "long-lost", title: "Long Lost", reason: "Not played since \(formatter.string(from: latest))",
                    plays: lost))
        }
        return mixes
    }

    fileprivate func discoverMix(id: String, title: String, reason: String, plays: [JellyfinDiscoverPlay]) throws -> Mix
    {
        let tracks = try plays.map { try playableTrack(from: $0.item) }
        var albums: Set<String> = []
        var covers: Set<URL> = []
        let coverURLs = tracks.compactMap { track -> URL? in
            guard let albumId = track.albumId, let cover = track.artworkURL,
                albums.insert(albumId).inserted, covers.insert(cover).inserted
            else { return nil }
            return cover
        }.prefix(4)
        return Mix(id: id, title: title, reason: reason, tracks: tracks, coverURLs: Array(coverURLs))
    }

    fileprivate func discoverJumpBackIn(from items: [Components.Schemas.BaseItemDto]) async throws -> [JumpBackInItem] {
        let plays = discoverDatedPlays(items)
        var albums: [String: Date] = [:]
        for play in plays {
            guard let id = play.item.albumId, !id.isEmpty else { continue }
            albums[id] = max(albums[id] ?? .distantPast, play.playedAt)
        }
        let artist = discoverDominantArtist(in: Array(plays.prefix(30)))
        let latestAlbums = albums.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return $0.key < $1.key
        }.prefix(artist == nil ? 24 : 23)
        var ids = latestAlbums.map(\.key)
        if let artist { ids.append(artist.id) }
        guard !ids.isEmpty else { return [] }
        var query = discoverQuery()
        query.ids = ids
        query.includeItemTypes = [.musicAlbum, .musicArtist]
        query.fields = [.dateCreated, .itemCounts]
        let response = try await client.getItems(.init(query: query))
        let summaries = try response.ok.body.json.items ?? []
        var tiles = try latestAlbums.compactMap { id, playedAt -> JumpBackInItem? in
            guard let item = summaries.first(where: { $0.id == id }) else { return nil }
            return .album(try discoverAlbumSummary(from: item), playedAt: playedAt)
        }
        if let artist {
            let summary: ArtistSummary
            if let item = summaries.first(where: { $0.id == artist.id }) {
                summary = try discoverArtistSummary(from: item)
            } else {
                summary = ArtistSummary(id: artist.id, name: artist.name)
            }
            tiles.append(.artist(summary, playedAt: artist.playedAt))
        }
        // Audio DTOs expose playlist entry IDs, not containing playlist IDs or membership.
        return tiles.sorted {
            if $0.playedAt != $1.playedAt { return $0.playedAt > $1.playedAt }
            return $0.id < $1.id
        }
    }

    fileprivate func discoverDominantArtist(in plays: [JellyfinDiscoverPlay]) -> JellyfinDiscoverArtist? {
        var artists: [String: JellyfinDiscoverArtist] = [:]
        for play in plays {
            let names = (play.item.artistItems?.isEmpty == false ? play.item.artistItems : play.item.albumArtists) ?? []
            var seen: Set<String> = []
            for name in names {
                guard let id = name.id, !id.isEmpty, seen.insert(id).inserted else { continue }
                var artist =
                    artists[id] ?? JellyfinDiscoverArtist(id: id, name: name.name ?? "", playedAt: play.playedAt)
                artist.count += 1
                artist.playedAt = max(artist.playedAt, play.playedAt)
                if let albumId = play.item.albumId, !albumId.isEmpty { artist.albumIds.insert(albumId) }
                artists[id] = artist
            }
        }
        return artists.values.filter { $0.count >= 5 && $0.albumIds.count >= 2 }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.playedAt != $1.playedAt { return $0.playedAt > $1.playedAt }
            return $0.id < $1.id
        }.first
    }

    fileprivate func discoverLibraryTrack(from item: Components.Schemas.BaseItemDto) throws -> LibraryTrack {
        let albumArtists = (item.albumArtists ?? []).compactMap(\.name) + [item.albumArtist].compactMap { $0 }
        var seen = Set(albumArtists.map(Self.discoverFolded))
        let featuring = (item.artists ?? []).filter { !$0.isEmpty && seen.insert(Self.discoverFolded($0)).inserted }
        return LibraryTrack(
            track: try playableTrack(from: item),
            playCount: item.userData?.value1.playCount.map(Int.init) ?? 0,
            isFavorite: item.userData?.value1.isFavorite ?? false,
            featuring: featuring
        )
    }

    fileprivate func discoverAlbumSummary(from item: Components.Schemas.BaseItemDto) throws -> AlbumSummary {
        guard let id = item.id, !id.isEmpty else { throw JellyfinDiscoverError.missingItemId }
        return AlbumSummary(
            id: id, title: item.name ?? "",
            artist: item.albumArtist ?? item.albumArtists?.first?.name ?? item.artists?.first ?? "",
            year: item.productionYear.map(Int.init),
            artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]),
            dateAdded: item.dateCreated?.known
        )
    }

    fileprivate func discoverArtistSummary(from item: Components.Schemas.BaseItemDto) throws -> ArtistSummary {
        guard let id = item.id, !id.isEmpty else { throw JellyfinDiscoverError.missingItemId }
        return ArtistSummary(
            id: id, name: item.name ?? "",
            artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]),
            albumCount: item.albumCount.map(Int.init), songCount: item.songCount.map(Int.init)
        )
    }

    fileprivate func discoverPlaylistSummary(from item: Components.Schemas.BaseItemDto) throws -> PlaylistSummary {
        guard let id = item.id, !id.isEmpty else { throw JellyfinDiscoverError.missingItemId }
        return PlaylistSummary(
            id: id, name: item.name ?? "",
            songCount: item.childCount.map(Int.init) ?? item.songCount.map(Int.init) ?? 0,
            duration: (item.runTimeTicks ?? item.cumulativeRunTimeTicks).map { Double($0) / 10_000_000 } ?? 0,
            artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]),
            dateCreated: item.dateCreated?.known
        )
    }

    fileprivate static func discoverFolded(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    fileprivate static func discoverMatchTier(name: String, term: String) -> Int {
        let name = discoverFolded(name)
        let term = discoverFolded(term)
        if name == term { return 0 }
        if name.hasPrefix(term) { return 1 }
        return name.contains(term) ? 2 : 3
    }

    fileprivate static func discoverCredits(from people: [Components.Schemas.BaseItemPerson]) -> [Credit] {
        var groups: [String: [String]] = [:]
        var order: [String] = []
        for person in people {
            guard let name = person.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                continue
            }
            let type = person._type?.value1
            let detail = person.role?.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = [type?.rawValue, detail].compactMap { $0 }.first {
                ["composer", "lyricist", "producer"].contains(discoverFolded($0))
            }
            let role: String
            switch kind.map(discoverFolded) {
            case "composer": role = "Written by"
            case "lyricist": role = "Lyrics by"
            case "producer": role = "Produced by"
            default:
                if let type, type != .unknown {
                    role = type.rawValue
                } else if let detail, !detail.isEmpty {
                    role = detail
                } else {
                    continue
                }
            }
            if groups[role] == nil { order.append(role) }
            if !(groups[role] ?? []).contains(where: { discoverFolded($0) == discoverFolded(name) }) {
                groups[role, default: []].append(name)
            }
        }
        let priority = ["Written by", "Lyrics by", "Produced by"]
        return (priority.filter { groups[$0] != nil } + order.filter { !priority.contains($0) }).map {
            Credit(role: $0, names: groups[$0] ?? [])
        }
    }
}

private enum JellyfinDiscoverError: Error {
    case invalidLimit
    case missingItemId
}

private struct JellyfinDiscoverPlay {
    let item: Components.Schemas.BaseItemDto
    let playedAt: Date
}

private struct JellyfinDiscoverArtist {
    let id: String
    let name: String
    var playedAt: Date
    var count = 0
    var albumIds: Set<String> = []
}

private struct JellyfinDiscoverSearchHit {
    let hit: SearchHit
    let tier: Int
    let kind: Int
    let playCount: Int32
    let index: Int
}
