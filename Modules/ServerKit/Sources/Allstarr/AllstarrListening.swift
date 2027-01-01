import Foundation
import SongbirdModels

/// The listener's stats, Recap, taste and sound. Answers follow allstarr's published contract while
/// accepting older spellings: a missing or renamed field leaves its number out instead of failing the page.
public struct AllstarrListening: Sendable {
    public let connection: JellyfinConnection
    public let capabilities: AllstarrCapabilities?
    private let client: AllstarrJSONClient

    public init(connection: JellyfinConnection, capabilities: AllstarrCapabilities?, session: URLSession = .api) {
        self.connection = connection
        self.capabilities = capabilities
        client = AllstarrJSONClient(connection: connection, session: session)
    }

    public var supportsStats: Bool { connection.isAllstarr && capabilities?.supports(.stats) == true }
    public var supportsTaste: Bool { connection.isAllstarr && capabilities?.supports(.taste) == true }
    public var supportsSound: Bool { connection.isAllstarr && capabilities?.supports(.sound) == true }

    /// The listener's stats for `period`. `year` picks the calendar year for `.year`, which is also a Recap; days
    /// and hours follow `timeZone`. Nil when the server doesn't offer stats.
    public func stats(
        _ period: ListeningPeriod, year: Int? = nil, timeZone: TimeZone = .current
    ) async throws -> ListeningStats? {
        guard supportsStats else { return nil }
        // A period or a calendar year, never both: the server refuses the two together (400), and for ten days
        // "This year" and every Recap answered "Couldn't load your listening".
        var query = [
            period == .year && year != nil
                ? URLQueryItem(name: "year", value: year.map(String.init))
                : URLQueryItem(name: "period", value: period.rawValue)
        ]
        query.append(URLQueryItem(name: "timeZoneId", value: timeZone.identifier))
        guard let answer = try await read("allstarr/v1/me/stats", query: query, as: ListeningStatsAnswer.self) else {
            return nil
        }
        return answer.stats(
            period: period, year: period == .year ? year : nil, timeZone: timeZone, connection: connection)
    }

    /// What the listener has played lately and usually plays. Nil when the server doesn't offer taste.
    public func taste() async throws -> ListeningTaste? {
        guard supportsTaste else { return nil }
        return try await read("allstarr/v1/me/taste", as: ListeningTasteAnswer.self)?.taste(connection: connection)
    }

    /// How the listener's finished songs sound next to the library. Nil when the server doesn't offer it.
    public func sound() async throws -> ListeningSound? {
        guard supportsSound else { return nil }
        do {
            let answer = try await client.get("allstarr/v1/me/sound", as: ListeningSoundAnswer.self)
            return answer.sound()
        } catch AllstarrServiceError.notFound {
            return .needsListening
        } catch AllstarrServiceError.conflict {
            // A server may say "not enough finished songs yet" with an error rather than an empty answer.
            return .needsListening
        } catch AllstarrServiceError.server(let statusCode, _, _) where statusCode == 422 {
            return .needsListening
        }
    }

    /// Reads a route, treating a route the server doesn't have (404) as nothing to show.
    private func read<Value: Decodable & Sendable>(
        _ path: String, query: [URLQueryItem] = [], as type: Value.Type
    ) async throws -> Value? {
        do {
            return try await client.get(path, query: query, as: type)
        } catch AllstarrServiceError.notFound {
            return nil
        }
    }
}

// MARK: - Answers as allstarr sends them

/// One ranked entry: a song, artist, album, genre or new artist. Each kind takes the fields it needs.
struct ListeningItemAnswer: Decodable, Sendable {
    var id: String?
    var songId: String?
    var albumId: String?
    var artistId: String?
    var title: String?
    var name: String?
    var artist: String?
    var album: String?
    var year: Int?
    var playCount: Int?
    var artworkPath: String?
    var firstPlayAt: ListeningMoment?

    init(from decoder: any Decoder) throws {
        guard let fields = try? decoder.container(keyedBy: ListeningField.self) else {
            // Genres may come as bare names.
            name = try decoder.singleValueContainer().decode(String.self)
            return
        }
        // allstarr names a thing by its own id (`trk_…`, `art_…`, `alb_…`) and, beside it, by the id the app plays and
        // opens pages by: the media server's for something in the library, the older `ext-` id for something on a
        // service. allstarr's id on its own opens nothing here, so an entry that has only that keeps no id.
        let own = Self.openableID(in: fields)
        id = own ?? Self.unlessServerID(fields.text("id", "itemId"))
        songId = own ?? Self.unlessServerID(fields.text("songId", "trackId"))
        albumId = fields.text("albumId")
        artistId = fields.text("artistId")
        title = fields.text("title", "songTitle")
        name = fields.text("name", "genre", "tag")
        artist = fields.text("artist", "artistName", "albumArtist")
        if artist == nil, let nested = fields.fields("artist") {
            artist = nested.text("name")
            artistId = artistId ?? Self.openableID(in: nested) ?? Self.unlessServerID(nested.text("id", "artistId"))
        }
        // `artist` is who the plays were counted under, often only the first of several. The song rows credit every
        // artist beside it; the first credit is the one its page opens.
        if let credited = fields.list(Reference.self, "artists"), !credited.isEmpty {
            let names = credited.map(\.name)
            artist = artist.map { TrackArtist.line($0, naming: names) } ?? TrackArtist.line(names)
            artistId = artistId ?? credited.first?.id
        }
        album = fields.text("album", "albumTitle")
        if album == nil, let nested = fields.fields("album") {
            album = nested.text("title", "name")
            albumId = albumId ?? Self.openableID(in: nested) ?? Self.unlessServerID(nested.text("id", "albumId"))
        }
        year = fields.integer("year", "productionYear")
        playCount = fields.integer("playCount", "plays", "count")
        artworkPath =
            fields.text("artworkUrl", "artworkURL", "coverUrl", "imageUrl") ?? fields.fields("artwork")?.text("url")
        firstPlayAt = fields.moment("firstPlayAt", "firstPlayedAt", "firstPlay")
    }

    /// The id a page opens or the player plays by, when the entry carries one beside allstarr's own.
    private static func openableID(in fields: KeyedDecodingContainer<ListeningField>) -> String? {
        if let library = fields.text("libraryItemId", "libraryId") { return library }
        let aliases = fields.list(String.self, "aliases") ?? []
        return aliases.first { $0.hasPrefix("ext-") } ?? aliases.first
    }

    private static func unlessServerID(_ id: String?) -> String? {
        guard let id, !["trk_", "art_", "alb_", "pl_", "mix_"].contains(where: id.hasPrefix) else { return nil }
        return id
    }

    /// One credited artist on a song row.
    private struct Reference: Decodable {
        let id: String?
        let name: String

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: ListeningField.self)
            guard let name = fields.text("name") else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "An artist without a name"))
            }
            self.name = name
            id = ListeningItemAnswer.openableID(in: fields) ?? ListeningItemAnswer.unlessServerID(fields.text("id"))
        }
    }
}

/// Plays in one day or month of the timeline, or the biggest day.
struct ListeningBucketAnswer: Decodable, Sendable {
    var start: ListeningMoment?
    var playCount: Int?
    var milliseconds: Double?

    init(start: ListeningMoment?, playCount: Int?) {
        self.start = start
        self.playCount = playCount
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        start = fields.moment("start", "date", "day", "month", "bucket", "period", "key", "startsAt", "from")
        playCount = fields.integer("playCount", "plays", "count", "value")
        milliseconds = fields.number(
            "estimatedTimeMilliseconds", "timeMilliseconds", "durationMilliseconds", "durationMs", "milliseconds"
        )
    }
}

/// One hour of `byHour`: a bare count in hour order, or an object naming its hour.
struct ListeningHourAnswer: Decodable, Sendable {
    var hour: Int?
    var playCount: Int?

    init(from decoder: any Decoder) throws {
        if let fields = try? decoder.container(keyedBy: ListeningField.self) {
            hour = fields.integer("hour", "h")
            playCount = fields.integer("playCount", "plays", "count", "value")
        } else {
            // Hourly arrays are positional, so an unreadable count must keep its slot.
            let value = try? decoder.singleValueContainer().decode(Double.self)
            playCount = value.flatMap(ListeningField.whole) ?? 0
        }
    }
}

struct ListeningStatsAnswer: Decodable, Sendable {
    var periodFrom: ListeningMoment?
    var periodTo: ListeningMoment?
    var periodTimeZoneID: String?
    var playCount: Int?
    var activeDays: Int?
    var uniqueSongs: Int?
    var uniqueArtists: Int?
    var estimatedTimeMilliseconds: Double?
    var firstPlayAt: ListeningMoment?
    var observedSince: ListeningMoment?
    var coverage: Double?
    var unknownSongIdentityCount: Int?
    var unknownDurationCount: Int?
    var importedCount: Int?
    var shortPlayCount: Int?
    var topSongs: [ListeningItemAnswer] = []
    var topArtists: [ListeningItemAnswer] = []
    var topAlbums: [ListeningItemAnswer] = []
    var topGenres: [ListeningItemAnswer] = []
    var newArtists: [ListeningItemAnswer] = []
    var newArtistCount: Int?
    var timeline: [ListeningBucketAnswer] = []
    var timelineUnit: String?
    var byHour: [ListeningHourAnswer] = []
    /// `byHour` sent as an object keyed by hour ("0" to "23").
    var byHourKeyed: [Int: Int] = [:]
    var biggestDay: ListeningBucketAnswer?
    var longestStreakDays: Int?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        let period = fields.fields("period")
        periodFrom = period?.moment("from")
        periodTo = period?.moment("to")
        periodTimeZoneID = period?.text("timeZoneId")
        playCount = fields.integer("playCount", "plays", "totalPlays")
        activeDays = fields.integer("activeDays")
        uniqueSongs = fields.integer("uniqueSongs", "uniqueSongCount")
        uniqueArtists = fields.integer("uniqueArtists", "uniqueArtistCount")
        estimatedTimeMilliseconds = fields.number(
            "estimatedTimeFromSongLengthsMilliseconds", "estimatedTimeMilliseconds", "estimatedTimeMs",
            "timeMilliseconds", "listeningTimeMilliseconds"
        )
        firstPlayAt = fields.moment("firstPlayAt")
        observedSince = fields.moment("observedSince")
        coverage = fields.number("coverage")
        let coverageFields = fields.fields("coverage")
        if coverage == nil { coverage = coverageFields?.number("fraction", "ratio", "value", "percent") }
        // Published coverage counts describe missing metadata, not a fraction of the period observed.
        unknownSongIdentityCount = coverageFields?.integer("unknownSongIdentityCount")
        unknownDurationCount = coverageFields?.integer("unknownDurationCount")
        importedCount = fields.integer("importedCount", "importedPlayCount")
        shortPlayCount = fields.integer("shortPlayCount", "shortPlays")
        topSongs = fields.list(ListeningItemAnswer.self, "topSongs") ?? []
        topArtists = fields.list(ListeningItemAnswer.self, "topArtists") ?? []
        topAlbums = fields.list(ListeningItemAnswer.self, "topAlbums") ?? []
        topGenres = fields.list(ListeningItemAnswer.self, "topGenres") ?? []
        newArtists = fields.list(ListeningItemAnswer.self, "newArtists") ?? []
        newArtistCount = fields.integer("newArtistCount")
        if let buckets = fields.list(ListeningBucketAnswer.self, "timeline") {
            timeline = buckets
        } else if let nested = fields.fields("timeline") {
            timeline = nested.list(ListeningBucketAnswer.self, "buckets", "points", "items", "days", "months") ?? []
            timelineUnit = nested.text("unit", "granularity", "bucket", "bucketSize")
        }
        timelineUnit = timelineUnit ?? fields.text("timelineUnit", "timelineGranularity")
        if let hours = fields.list(ListeningHourAnswer.self, "byHour") {
            byHour = hours
        } else if let nested = fields.fields("byHour") {
            for key in nested.allKeys {
                guard let hour = Int(key.stringValue), let count = nested.integer(key.stringValue) else { continue }
                byHourKeyed[hour] = count
            }
        }
        biggestDay = try? fields.decode(ListeningBucketAnswer.self, forKey: ListeningField("biggestDay"))
        if biggestDay == nil, let day = fields.moment("biggestDay") {
            biggestDay = ListeningBucketAnswer(start: day, playCount: fields.integer("biggestDayPlayCount"))
        }
        longestStreakDays =
            fields.integer("longestStreakDays")
            ?? fields.fields("longestStreak")?.integer("days", "length", "count")
            ?? fields.integer("longestStreak")
    }
}

struct ListeningStrengthAnswer: Decodable, Sendable {
    var name: String?
    var strength: Double?
    var id: String?
    var artworkPath: String?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        name = fields.text("name", "tag", "artist", "title")
        strength = fields.number("strength", "score", "weight", "value")
        id = fields.text("artistId", "id")
        artworkPath = fields.text("artworkUrl", "artworkURL", "imageUrl") ?? fields.fields("artwork")?.text("url")
    }
}

struct ListeningLayerAnswer: Decodable, Sendable {
    var tags: [ListeningStrengthAnswer] = []
    var artists: [ListeningStrengthAnswer] = []

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        tags = fields.list(ListeningStrengthAnswer.self, "tags", "genres") ?? []
        artists = fields.list(ListeningStrengthAnswer.self, "artists") ?? []
    }
}

struct ListeningNudgeAnswer: Decodable, Sendable {
    var name: String?
    var kind: String?
    var direction: String?
    var weight: Double?
    var expiresAt: ListeningMoment?

    init(from decoder: any Decoder) throws {
        if let fields = try? decoder.container(keyedBy: ListeningField.self) {
            name = fields.text("name", "label", "tag", "artist", "value", "target")
            kind = fields.text("kind", "type")
            direction = fields.text("direction", "action", "mode")
            weight = fields.number("weight", "strength", "amount", "delta")
            expiresAt = fields.moment("expiresAt")
        } else {
            name = try decoder.singleValueContainer().decode(String.self)
        }
    }
}

struct ListeningTasteAnswer: Decodable, Sendable {
    var lately: ListeningLayerAnswer?
    var usually: ListeningLayerAnswer?
    var latelyWeight: Double?
    var paused: Bool?
    var useImportedHistory: Bool?
    var nudges: [ListeningNudgeAnswer] = []

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        // The two layers may sit at the top or under "layers".
        let layers = fields.fields("layers") ?? fields
        lately = try? layers.decode(ListeningLayerAnswer.self, forKey: ListeningField("lately"))
        usually = try? layers.decode(ListeningLayerAnswer.self, forKey: ListeningField("usually"))
        latelyWeight = fields.number("latelyWeight", "recentWeight")
        paused = fields.flag("paused", "isPaused")
        useImportedHistory = fields.flag("useImportedHistory", "usesImportedHistory", "includeImportedHistory")
        nudges = fields.list(ListeningNudgeAnswer.self, "nudges") ?? []
    }
}

struct ListeningTraitAnswer: Decodable, Sendable {
    var name: String?
    var difference: Double?
    var lean: String?
    var value: Double?
    var libraryValue: Double?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        name = fields.text("name", "trait", "mood")
        difference = fields.number("difference", "delta", "diff")
        lean = fields.text("lean", "direction")
        value = fields.number("value", "listener", "you", "score")
        libraryValue = fields.number("library", "libraryValue")
    }
}

struct ListeningSoundAnswer: Decodable, Sendable {
    var traits: [ListeningTraitAnswer] = []
    var tempo: Double?
    var libraryTempo: Double?
    var songCount: Int?
    var skippedSongCount: Int?
    var librarySongCount: Int?
    var requiredSongCount: Int?
    var ready: Bool?
    var state: String?
    var at: ListeningMoment?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: ListeningField.self)
        traits = fields.list(ListeningTraitAnswer.self, "traits", "moods") ?? []
        // Tempo is a number of beats per minute, or an object holding one.
        let tempoFields = fields.fields("tempo")
        tempo =
            fields.number("tempo", "tempoBpm", "bpm")
            ?? tempoFields?.number("bpm", "average", "mean", "median", "value", "listener")
        libraryTempo =
            fields.number("libraryTempo", "libraryTempoBpm", "libraryBpm")
            ?? fields.fields("libraryTempo")?.number("bpm", "average", "mean", "median", "value")
            ?? tempoFields?.number("library")
        songCount = fields.integer(
            "songs", "songCount", "finishedSongCount", "finishedSongs", "listenedSongCount", "analyzedSongCount",
            "sampleSize"
        )
        skippedSongCount = fields.integer("skippedSongs")
        librarySongCount = fields.integer("librarySongs", "librarySongCount", "libraryCount")
        requiredSongCount = fields.integer(
            "requiredSongCount", "minimumSongCount", "minimumSongs", "requiredSongs", "required"
        )
        ready = fields.flag("ready", "isReady", "available")
        state = fields.text("state", "status")
        at = fields.moment("at")
    }
}

// MARK: - Answers as Songbird shows them

extension ListeningStatsAnswer {
    func stats(
        period: ListeningPeriod, year: Int?, timeZone: TimeZone, connection: JellyfinConnection
    ) -> ListeningStats {
        let buckets = timeline.compactMap { $0.bucket(timeZone: timeZone) }.sorted { $0.start < $1.start }
        return ListeningStats(
            period: period, year: year, playCount: playCount ?? 0, activeDays: activeDays,
            uniqueSongs: uniqueSongs, uniqueArtists: uniqueArtists,
            estimatedTime: estimatedTimeMilliseconds.map { max(0, $0) / 1_000 },
            firstPlayAt: firstPlayAt?.date(in: timeZone), observedSince: observedSince?.date(in: timeZone),
            // A coverage past 1 is a percentage.
            coverage: coverage.map { min(1, max(0, $0 > 1 ? $0 / 100 : $0)) },
            importedCount: importedCount, shortPlayCount: shortPlayCount,
            topSongs: topSongs.compactMap { $0.songEntry(connection: connection) },
            topArtists: topArtists.compactMap { $0.artistEntry(connection: connection, timeZone: timeZone) },
            topAlbums: topAlbums.compactMap { $0.albumEntry(connection: connection) },
            topGenres: topGenres.compactMap { item in
                (item.name ?? item.title).map { ListeningStats.Genre(name: $0, playCount: item.playCount) }
            },
            newArtists: newArtists.compactMap { $0.artistEntry(connection: connection, timeZone: timeZone) },
            newArtistCount: newArtistCount,
            timeline: buckets,
            timelineUnit: Self.unit(timelineUnit, buckets: buckets, period: period),
            byHour: hours,
            biggestDay: biggestDay?.bucket(timeZone: timeZone),
            longestStreakDays: longestStreakDays
        )
    }

    /// 24 counts, midnight first, however allstarr laid them out; none when it sent no hours.
    var hours: [Int] {
        var hours = Array(repeating: 0, count: 24)
        if !byHourKeyed.isEmpty {
            for (hour, count) in byHourKeyed where (0..<24).contains(hour) { hours[hour] = count }
        } else if byHour.contains(where: { $0.hour != nil }) {
            for entry in byHour {
                guard let hour = entry.hour, (0..<24).contains(hour) else { continue }
                hours[hour] += entry.playCount ?? 0
            }
        } else if !byHour.isEmpty {
            for (hour, entry) in byHour.prefix(24).enumerated() { hours[hour] = entry.playCount ?? 0 }
        } else {
            return []
        }
        return hours
    }

    /// The unit allstarr named, else the one the buckets' spacing shows, else the period's usual one.
    static func unit(
        _ name: String?, buckets: [ListeningStats.Bucket], period: ListeningPeriod
    ) -> ListeningStats.TimelineUnit {
        if let name = name?.lowercased() {
            if name.contains("month") { return .month }
            if name.contains("week") { return .week }
            if name.contains("day") || name.contains("daily") { return .day }
        }
        if buckets.count > 1 {
            let gap = buckets[1].start.timeIntervalSince(buckets[0].start)
            if gap >= 27 * 86_400 { return .month }
            if gap >= 6 * 86_400 { return .week }
            return .day
        }
        return period == .week || period == .month ? .day : .month
    }
}

extension ListeningBucketAnswer {
    func bucket(timeZone: TimeZone) -> ListeningStats.Bucket? {
        guard let start = start?.date(in: timeZone) else { return nil }
        return ListeningStats.Bucket(
            start: start, playCount: max(0, playCount ?? 0), time: milliseconds.map { max(0, $0) / 1_000 }
        )
    }
}

extension ListeningItemAnswer {
    func songEntry(connection: JellyfinConnection) -> ListeningStats.Song? {
        guard let title = self.title ?? name else { return nil }
        return ListeningStats.Song(
            id: songId ?? id, title: title, artist: artist, artistId: artistId, album: album, albumId: albumId,
            playCount: max(0, playCount ?? 0), artworkURL: connection.allstarrResourceURL(artworkPath)
        )
    }

    func artistEntry(connection: JellyfinConnection, timeZone: TimeZone) -> ListeningStats.Artist? {
        guard let name = self.name ?? artist ?? title else { return nil }
        return ListeningStats.Artist(
            id: artistId ?? id, name: name, playCount: max(0, playCount ?? 0),
            artworkURL: connection.allstarrResourceURL(artworkPath), firstPlayAt: firstPlayAt?.date(in: timeZone)
        )
    }

    func albumEntry(connection: JellyfinConnection) -> ListeningStats.Album? {
        guard let title = self.title ?? album ?? name else { return nil }
        return ListeningStats.Album(
            id: albumId ?? id, title: title, artist: artist, artistId: artistId, year: year,
            playCount: max(0, playCount ?? 0), artworkURL: connection.allstarrResourceURL(artworkPath)
        )
    }
}

extension ListeningTasteAnswer {
    func taste(connection: JellyfinConnection) -> ListeningTaste {
        func strengths(_ values: [ListeningStrengthAnswer]) -> [ListeningTaste.Strength] {
            values.compactMap { value in
                guard let name = value.name else { return nil }
                return ListeningTaste.Strength(
                    name: name, strength: min(100, max(0, value.strength ?? 0)), id: value.id,
                    artworkURL: connection.allstarrResourceURL(value.artworkPath)
                )
            }
        }
        func layer(_ value: ListeningLayerAnswer?) -> ListeningTaste.Layer {
            ListeningTaste.Layer(tags: strengths(value?.tags ?? []), artists: strengths(value?.artists ?? []))
        }
        return ListeningTaste(
            lately: layer(lately), usually: layer(usually),
            // A weight past 1 is a percentage.
            latelyWeight: latelyWeight.map { min(1, max(0, $0 > 1 ? $0 / 100 : $0)) },
            isPaused: paused ?? false, usesImportedHistory: useImportedHistory,
            nudges: nudges.compactMap { nudge in
                guard let name = nudge.name else { return nil }
                return ListeningTaste.Nudge(name: name, kind: nudge.kind, direction: Self.direction(nudge))
            }
        )
    }

    static func direction(_ nudge: ListeningNudgeAnswer) -> ListeningTaste.Nudge.Direction? {
        switch nudge.direction?.lowercased() {
        case "more", "up", "boost", "increase", "plus", "like", "favor", "favour": return .more
        case "less", "down", "reduce", "decrease", "minus", "avoid", "block", "hide", "fewer": return .less
        default:
            guard let weight = nudge.weight, weight != 0 else { return nil }
            return weight > 0 ? .more : .less
        }
    }
}

extension ListeningSoundAnswer {
    func sound() -> ListeningSound {
        let required = max(1, requiredSongCount ?? ListeningSound.defaultRequiredSongCount)
        let traits = self.traits.compactMap { trait -> ListeningSound.Trait? in
            guard let name = trait.name else { return nil }
            let difference =
                trait.difference
                ?? trait.value.flatMap { value in trait.libraryValue.map { value - $0 } }
                ?? 0
            return ListeningSound.Trait(
                name: name, difference: difference, lean: Self.lean(trait.lean, difference: difference))
        }
        let waiting =
            state.map { state in
                let key = state.lowercased().filter(\.isLetter)
                return [
                    "needslistening", "insufficient", "insufficientdata", "notenough", "notenoughdata", "learning",
                    "pending",
                ]
                .contains(key)
            } ?? false
        let hasEnough = songCount.map { $0 >= required } ?? true
        return ListeningSound(
            traits: traits, tempo: tempo.flatMap { $0 > 0 ? $0 : nil },
            libraryTempo: libraryTempo.flatMap { $0 > 0 ? $0 : nil },
            songCount: songCount, librarySongCount: librarySongCount, requiredSongCount: required,
            isReady: (ready ?? true) && !waiting && hasEnough && !traits.isEmpty
        )
    }

    static func lean(_ name: String?, difference: Double) -> ListeningSound.Lean {
        if let name, let value = Int(name) {
            if value > 0 { return .above }
            if value < 0 { return .below }
            return .even
        }
        switch name?.lowercased() {
        case "above", "higher", "more", "up", "positive": return .above
        case "below", "lower", "less", "down", "negative": return .below
        case "even", "same", "similar", "neutral", "none", "equal": return .even
        default:
            if difference > 0 { return .above }
            if difference < 0 { return .below }
            return .even
        }
    }
}

// MARK: - Reading leniently

/// A field name allstarr might use. Answers are read by name so each value can try the spellings it may come under.
struct ListeningField: CodingKey {
    let stringValue: String
    var intValue: Int?

    init(_ name: String) {
        stringValue = name
    }

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }

    /// A count from a JSON number, or nil for one that's negative, fractional nonsense or too large to hold.
    static func whole(_ value: Double) -> Int? {
        guard value.isFinite, value >= 0, value < 1e15 else { return nil }
        return Int(value.rounded())
    }
}

/// One list entry, skipped rather than failing the whole answer when it can't be read.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Value.self)
    }
}

/// A time as allstarr sent it: ISO 8601 text, a calendar day or month, or seconds or milliseconds since 1970.
enum ListeningMoment: Hashable, Sendable {
    case text(String)
    case number(Double)

    private static let timestamp = Date.ISO8601FormatStyle()
    private static let preciseTimestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// The moment, reading a bare day or month as its start where the listener is.
    func date(in timeZone: TimeZone) -> Date? {
        switch self {
        case .number(let value):
            guard value.isFinite, value > 0 else { return nil }
            // Seconds since 1970 stay below 10^11 until the year 5138, so anything larger is milliseconds.
            return Date(timeIntervalSince1970: value >= 100_000_000_000 ? value / 1_000 : value)
        case .text(let text):
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let day = Self.calendarDate(text, timeZone: timeZone) { return day }
            if let date = try? Self.preciseTimestamp.parse(text) { return date }
            if let date = try? Self.timestamp.parse(text) { return date }
            // Offsets written as +05:00, which the format styles above may not read.
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: text)
        }
    }

    /// "2026-11-09" or "2026-11" as the start of that day or month in `timeZone`.
    static func calendarDate(_ text: String, timeZone: TimeZone) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts[0].count == 4,
            parts.dropFirst().allSatisfy({ $0.count == 2 })
        else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, (1...12).contains(numbers[1]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = numbers.count == 3 ? numbers[2] : 1
        guard let date = calendar.date(from: DateComponents(year: numbers[0], month: numbers[1], day: day)),
            calendar.component(.day, from: date) == day
        else { return nil }
        return date
    }
}

extension KeyedDecodingContainer where Key == ListeningField {
    /// The first of `names` holding a number, also read from numeric text.
    func number(_ names: String...) -> Double? {
        for name in names {
            let key = ListeningField(name)
            if let value = try? decode(Double.self, forKey: key) {
                if value.isFinite { return value }
            } else if let text = try? decode(String.self, forKey: key),
                let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite
            {
                return value
            }
        }
        return nil
    }

    /// The first of `names` holding a count.
    func integer(_ names: String...) -> Int? {
        for name in names {
            let key = ListeningField(name)
            if let value = try? decode(Double.self, forKey: key) {
                if let whole = ListeningField.whole(value) { return whole }
            } else if let text = try? decode(String.self, forKey: key),
                let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                let whole = ListeningField.whole(value)
            {
                return whole
            }
        }
        return nil
    }

    /// The first of `names` holding text that isn't blank. Numbers count too, since some ids arrive as numbers.
    func text(_ names: String...) -> String? {
        for name in names {
            let key = ListeningField(name)
            if let value = try? decode(String.self, forKey: key) {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            } else if let value = try? decode(Int.self, forKey: key) {
                return String(value)
            }
        }
        return nil
    }

    /// The first of `names` holding a yes or no, also read from 0 and 1 or "true" and "false".
    func flag(_ names: String...) -> Bool? {
        for name in names {
            let key = ListeningField(name)
            if let value = try? decode(Bool.self, forKey: key) { return value }
            if let value = try? decode(Int.self, forKey: key) { return value != 0 }
            if let value = try? decode(String.self, forKey: key) {
                switch value.lowercased() {
                case "true", "yes", "1", "on": return true
                case "false", "no", "0", "off": return false
                default: continue
                }
            }
        }
        return nil
    }

    /// The first of `names` holding a time, as text or a number.
    func moment(_ names: String...) -> ListeningMoment? {
        for name in names {
            let key = ListeningField(name)
            if let value = try? decode(String.self, forKey: key) {
                if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .text(value) }
            } else if let value = try? decode(Double.self, forKey: key) {
                return .number(value)
            }
        }
        return nil
    }

    /// The first of `names` holding an object.
    func fields(_ names: String...) -> KeyedDecodingContainer<ListeningField>? {
        for name in names {
            if let nested = try? nestedContainer(keyedBy: ListeningField.self, forKey: ListeningField(name)) {
                return nested
            }
        }
        return nil
    }

    /// The first of `names` holding a list, without the entries that can't be read.
    func list<Item: Decodable>(_ type: Item.Type, _ names: String...) -> [Item]? {
        for name in names {
            if let items = try? decode([Lossy<Item>].self, forKey: ListeningField(name)) {
                return items.compactMap(\.value)
            }
        }
        return nil
    }
}
