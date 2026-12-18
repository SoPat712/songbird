import Foundation

/// The span a listening page covers. This year and a Recap both ask for `.year` with a year number.
public enum ListeningPeriod: String, CaseIterable, Codable, Hashable, Sendable {
    case week = "7d"
    case month = "30d"
    case year
    case all
}

/// The listener's plays over one period, as allstarr counts them: a play counts once the song finishes or has run
/// 30 seconds. Numbers allstarr didn't send stay nil, so a page can leave their tile out instead of showing a zero.
public struct ListeningStats: Codable, Hashable, Sendable {
    public var period: ListeningPeriod
    /// The calendar year a `.year` answer covers, which a Recap names.
    public var year: Int?
    public var playCount: Int
    public var activeDays: Int?
    public var uniqueSongs: Int?
    public var uniqueArtists: Int?
    /// Listening time in seconds, estimated from the lengths of the songs played.
    public var estimatedTime: TimeInterval?
    /// The listener's first counted play.
    public var firstPlayAt: Date?
    /// When allstarr started counting for this listener; plays before it are only here if they were imported.
    public var observedSince: Date?
    /// How much of the period allstarr was counting, from 0 to 1.
    public var coverage: Double?
    /// Plays that came from imported history rather than allstarr's own count.
    public var importedCount: Int?
    /// Plays that stopped before 30 seconds and so aren't in `playCount`.
    public var shortPlayCount: Int?
    public var topSongs: [Song]
    public var topArtists: [Artist]
    public var topAlbums: [Album]
    public var topGenres: [Genre]
    /// Artists first played in this period, most played first.
    public var newArtists: [Artist]
    /// Every artist first played in this period; `newArtists` lists only the first few.
    public var newArtistCount: Int?
    /// Plays per day or month, oldest first.
    public var timeline: [Bucket]
    public var timelineUnit: TimelineUnit
    /// Plays in each hour of the day where the listener is, midnight first: 24 values, or none.
    public var byHour: [Int]
    public var biggestDay: Bucket?
    public var longestStreakDays: Int?

    public init(
        period: ListeningPeriod, year: Int? = nil, playCount: Int, activeDays: Int? = nil, uniqueSongs: Int? = nil,
        uniqueArtists: Int? = nil, estimatedTime: TimeInterval? = nil, firstPlayAt: Date? = nil,
        observedSince: Date? = nil, coverage: Double? = nil, importedCount: Int? = nil, shortPlayCount: Int? = nil,
        topSongs: [Song] = [], topArtists: [Artist] = [], topAlbums: [Album] = [], topGenres: [Genre] = [],
        newArtists: [Artist] = [], newArtistCount: Int? = nil, timeline: [Bucket] = [],
        timelineUnit: TimelineUnit = .day, byHour: [Int] = [], biggestDay: Bucket? = nil, longestStreakDays: Int? = nil
    ) {
        self.period = period
        self.year = year
        self.playCount = playCount
        self.activeDays = activeDays
        self.uniqueSongs = uniqueSongs
        self.uniqueArtists = uniqueArtists
        self.estimatedTime = estimatedTime
        self.firstPlayAt = firstPlayAt
        self.observedSince = observedSince
        self.coverage = coverage
        self.importedCount = importedCount
        self.shortPlayCount = shortPlayCount
        self.topSongs = topSongs
        self.topArtists = topArtists
        self.topAlbums = topAlbums
        self.topGenres = topGenres
        self.newArtists = newArtists
        self.newArtistCount = newArtistCount
        self.timeline = timeline
        self.timelineUnit = timelineUnit
        self.byHour = byHour
        self.biggestDay = biggestDay
        self.longestStreakDays = longestStreakDays
    }

    /// Nothing counted yet: no plays and nothing ranked.
    public var isEmpty: Bool {
        playCount == 0 && topSongs.isEmpty && topArtists.isEmpty && topAlbums.isEmpty
    }

    /// The hour of the day with the most plays, or nil when no hour has any.
    public var peakHour: Int? {
        guard let peak = byHour.max(), peak > 0 else { return nil }
        return byHour.firstIndex(of: peak)
    }

    public struct Song: Codable, Hashable, Sendable {
        /// The song's library id, when allstarr matched it to one.
        public var id: String?
        public var title: String
        public var artist: String?
        public var artistId: String?
        public var album: String?
        public var albumId: String?
        public var playCount: Int
        public var artworkURL: URL?

        public init(
            id: String? = nil, title: String, artist: String? = nil, artistId: String? = nil, album: String? = nil,
            albumId: String? = nil, playCount: Int, artworkURL: URL? = nil
        ) {
            self.id = id
            self.title = title
            self.artist = artist
            self.artistId = artistId
            self.album = album
            self.albumId = albumId
            self.playCount = playCount
            self.artworkURL = artworkURL
        }
    }

    public struct Artist: Codable, Hashable, Sendable {
        public var id: String?
        public var name: String
        public var playCount: Int
        public var artworkURL: URL?
        /// When the listener first played them; sent for new artists.
        public var firstPlayAt: Date?

        public init(id: String? = nil, name: String, playCount: Int, artworkURL: URL? = nil, firstPlayAt: Date? = nil) {
            self.id = id
            self.name = name
            self.playCount = playCount
            self.artworkURL = artworkURL
            self.firstPlayAt = firstPlayAt
        }
    }

    public struct Album: Codable, Hashable, Sendable {
        public var id: String?
        public var title: String
        public var artist: String?
        public var artistId: String?
        public var year: Int?
        public var playCount: Int
        public var artworkURL: URL?

        public init(
            id: String? = nil, title: String, artist: String? = nil, artistId: String? = nil, year: Int? = nil,
            playCount: Int, artworkURL: URL? = nil
        ) {
            self.id = id
            self.title = title
            self.artist = artist
            self.artistId = artistId
            self.year = year
            self.playCount = playCount
            self.artworkURL = artworkURL
        }
    }

    public struct Genre: Codable, Hashable, Sendable {
        public var name: String
        public var playCount: Int?

        public init(name: String, playCount: Int? = nil) {
            self.name = name
            self.playCount = playCount
        }
    }

    /// Plays from `start`, which is the start of a day or month where the listener is.
    public struct Bucket: Codable, Hashable, Sendable {
        public var start: Date
        public var playCount: Int
        /// Listening time in seconds, when allstarr sent it.
        public var time: TimeInterval?

        public init(start: Date, playCount: Int, time: TimeInterval? = nil) {
            self.start = start
            self.playCount = playCount
            self.time = time
        }
    }

    public enum TimelineUnit: String, Codable, Hashable, Sendable {
        case day, week, month
    }
}

/// What the listener's plays say about their taste: what they've played lately and what they usually play,
/// each as tags and artists with a strength from 0 to 100.
public struct ListeningTaste: Codable, Hashable, Sendable {
    public var lately: Layer
    public var usually: Layer
    /// How much lately counts in the listener's taste, from 0 to 1.
    public var latelyWeight: Double?
    /// The listener stopped allstarr learning from new plays.
    public var isPaused: Bool
    /// Whether imported history counts toward the taste; nil when the server didn't say.
    public var usesImportedHistory: Bool?
    /// Steers the listener set by hand, such as more of a tag or less of an artist.
    public var nudges: [Nudge]

    public init(
        lately: Layer, usually: Layer, latelyWeight: Double? = nil, isPaused: Bool = false,
        usesImportedHistory: Bool? = nil, nudges: [Nudge] = []
    ) {
        self.lately = lately
        self.usually = usually
        self.latelyWeight = latelyWeight
        self.isPaused = isPaused
        self.usesImportedHistory = usesImportedHistory
        self.nudges = nudges
    }

    public var isEmpty: Bool { lately.isEmpty && usually.isEmpty }

    public struct Layer: Codable, Hashable, Sendable {
        public var tags: [Strength]
        public var artists: [Strength]

        public init(tags: [Strength] = [], artists: [Strength] = []) {
            self.tags = tags
            self.artists = artists
        }

        public var isEmpty: Bool { tags.isEmpty && artists.isEmpty }
    }

    public struct Strength: Codable, Hashable, Sendable {
        public var name: String
        /// From 0 to 100.
        public var strength: Double
        /// The artist's library id, for artists allstarr matched.
        public var id: String?
        public var artworkURL: URL?

        public init(name: String, strength: Double, id: String? = nil, artworkURL: URL? = nil) {
            self.name = name
            self.strength = strength
            self.id = id
            self.artworkURL = artworkURL
        }
    }

    public struct Nudge: Codable, Hashable, Sendable {
        public var name: String
        /// What the nudge is about, such as "tag" or "artist", as allstarr names it.
        public var kind: String?
        public var direction: Direction?

        public init(name: String, kind: String? = nil, direction: Direction? = nil) {
            self.name = name
            self.kind = kind
            self.direction = direction
        }

        public enum Direction: String, Codable, Hashable, Sendable {
            case more, less
        }
    }
}

/// How the songs the listener finishes sound next to their whole library. allstarr needs some finished
/// songs before it can say; until then `isReady` is false.
public struct ListeningSound: Codable, Hashable, Sendable {
    /// allstarr's documented threshold, used when an answer doesn't name its own.
    public static let defaultRequiredSongCount = 20

    public var traits: [Trait]
    /// The average tempo of the listener's songs, in beats per minute.
    public var tempo: Double?
    /// The average tempo across the library, in beats per minute.
    public var libraryTempo: Double?
    /// Finished songs the sound is based on.
    public var songCount: Int?
    /// Library songs the comparison is made against.
    public var librarySongCount: Int?
    /// Finished songs allstarr needs before it describes the sound.
    public var requiredSongCount: Int
    public var isReady: Bool

    public init(
        traits: [Trait], tempo: Double? = nil, libraryTempo: Double? = nil, songCount: Int? = nil,
        librarySongCount: Int? = nil, requiredSongCount: Int = ListeningSound.defaultRequiredSongCount,
        isReady: Bool = true
    ) {
        self.traits = traits
        self.tempo = tempo
        self.libraryTempo = libraryTempo
        self.songCount = songCount
        self.librarySongCount = librarySongCount
        self.requiredSongCount = requiredSongCount
        self.isReady = isReady
    }

    /// Not enough finished songs yet, with no counts to show.
    public static let needsListening = ListeningSound(traits: [], isReady: false)

    /// One quality, such as Energetic, and how far the listener's songs lean from the library's.
    public struct Trait: Codable, Hashable, Sendable {
        public var name: String
        /// The listener's songs minus the library, in allstarr's units; positive leans above.
        public var difference: Double
        public var lean: Lean

        public init(name: String, difference: Double, lean: Lean) {
            self.name = name
            self.difference = difference
            self.lean = lean
        }
    }

    public enum Lean: String, Codable, Hashable, Sendable {
        case above, below, even
    }
}
