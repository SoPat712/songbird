import Foundation
import Observation
import Synchronization

/// A catalog or serving source. Icons are shown for service streams and kept copies.
public struct AllstarrProvider: Hashable, Sendable {
    public var id: String
    public var name: String
    public var iconURL: URL?
    /// A one-color mark of the same brand (a black alpha mask), drawn tinted; nil on older servers.
    public var glyphURL: URL?

    /// Creates source metadata with authenticated icon resource URLs. `isNamedByServer` is false for a provider the app
    /// puts together for a page from what it knows: its name can be the id written as words.
    public init(id: String, name: String, iconURL: URL?, glyphURL: URL? = nil, isNamedByServer: Bool = true) {
        self.id = id
        self.name = name
        self.iconURL = iconURL
        self.glyphURL = glyphURL
        if isNamedByServer { ServiceNames.shared.remember(name, for: id) }
    }
}

/// The names the server has given its services, by id, for the few answers that carry only an id. The app has no list
/// of services of its own: which ones exist, and what they are called, is the server's to say.
///
/// Observable, since a page can be up before any answer has named its service: it wrote the id as words ("Orbit Relay")
/// and went on saying so beside a list that already had the service's name.
public final class ServiceNames: Observable, Sendable {
    public static let shared = ServiceNames()
    private let names = Mutex<[String: String]>([:])
    private let keeper = Mutex<(@Sendable ([String: String]) -> Void)?>(nil)
    private let registrar = ObservationRegistrar()
    /// Stands for all the names: they arrive together, and seldom.
    private var known: Int { names.withLock(\.count) }

    public init() {}

    /// Takes back the names an earlier run of the app was told, and hands over all of them whenever the server says a new
    /// one. Without them each start wrote the first services it showed by their ids.
    public func restore(_ kept: [String: String], keep: @escaping @Sendable ([String: String]) -> Void) {
        // What this run has been told already is newer.
        names.withLock { $0.merge(kept) { told, _ in told } }
        keeper.withLock { $0 = keep }
    }

    /// Keeps the latest name sent for an id. An id repeated as its own name says nothing.
    public func remember(_ name: String, for id: String) {
        guard !id.isEmpty, !name.isEmpty, name != id else { return }
        let changed = names.withLock { names -> [String: String]? in
            guard names[id] != name else { return nil }
            names[id] = name
            return names
        }
        guard let changed else { return }
        keeper.withLock { $0 }?(changed)
        // Answers are read off the main actor; the pages that show a name are on it.
        Task { @MainActor in registrar.withMutation(of: self, keyPath: \.known) {} }
    }

    /// Keeps a service's name for the spelling its album and artist ids carry too, which isn't always its id:
    /// `ext-apple-download-album-…` is Apple Music's, which goes by another id, and a page that knew only the album's
    /// id said "Apple Download". A song teaches none: its first id can be another service's.
    public func remember(_ name: String?, forItem itemID: String) {
        guard let name, itemID.hasPrefix("ext-"),
            let kind = itemID.range(of: "-(album|artist)-", options: .regularExpression)
        else { return }
        remember(name, for: String(itemID[..<kind.lowerBound].dropFirst("ext-".count)))
    }

    /// The name the server sent for this id, if any answer has carried one.
    public func name(for id: String) -> String? {
        registrar.access(self, keyPath: \.known)
        return names.withLock { $0[id] }
    }
}

/// Measured audio properties; bitrate is in bits per second and sample rate in hertz.
public struct AllstarrAudioFacts: Hashable, Sendable {
    public var format: String?
    public var codec: String?
    public var bitDepth: Int?
    public var sampleRate: Int?
    public var bitrate: Int?

    /// Creates measured properties without inferring unknown values.
    public init(format: String? = nil, codec: String?, bitDepth: Int?, sampleRate: Int?, bitrate: Int?) {
        self.format = format
        self.codec = codec
        self.bitDepth = bitDepth
        self.sampleRate = sampleRate
        self.bitrate = bitrate
    }
}

/// The listener's retained-copy state.
public enum AllstarrKeepState: String, Codable, Hashable, Sendable {
    case none, inProgress, kept, failed
}

/// The timing precision of stored lyrics.
public enum AllstarrLyricsFormat: String, Codable, Hashable, Sendable {
    case word, line, plain
}

/// Stored metadata supplementing a Jellyfin song.
public struct ItemFacts: Identifiable, Hashable, Sendable {
    public var id: String
    public var isExternal: Bool
    public var canonicalRecordingId: String?
    /// The recording is linked to `provider` alone, so nothing else can deliver the song.
    public var isOnlyAtProvider = false
    public var isrc: String?
    public var provider: AllstarrProvider?
    public var audio: AllstarrAudioFacts?
    public var explicit: Bool?
    public var saved: Bool
    public var keep: Keep
    public var match: Match?
    public var lyrics: Lyrics
    /// The listener's allstarr count, including imported plays; nil when not supplied.
    public var playCount: Int?
    /// The most recent allstarr listen, including imported history.
    public var lastPlayedAt: Date?
    /// The parts of a library song's file that can't be read, in seconds; empty when none are known. A part that
    /// reaches the song's end means the file stops early.
    public var damagedParts: [ClosedRange<TimeInterval>]

    /// Creates the listener's stored song facts.
    public init(
        id: String, isExternal: Bool, canonicalRecordingId: String?, isrc: String?,
        provider: AllstarrProvider?, audio: AllstarrAudioFacts?, explicit: Bool?, saved: Bool,
        keep: Keep, match: Match?, lyrics: Lyrics, playCount: Int? = nil, lastPlayedAt: Date? = nil,
        damagedParts: [ClosedRange<TimeInterval>] = []
    ) {
        self.id = id
        self.isExternal = isExternal
        self.canonicalRecordingId = canonicalRecordingId
        self.isrc = isrc
        self.provider = provider
        self.audio = audio
        self.explicit = explicit
        self.saved = saved
        self.keep = keep
        self.match = match
        self.lyrics = lyrics
        self.playCount = playCount
        self.lastPlayedAt = lastPlayedAt
        self.damagedParts = damagedParts
    }

    /// Retention progress, measured from zero to one when known.
    public struct Keep: Hashable, Sendable {
        public var state: AllstarrKeepState
        public var progress: Double?

        /// Creates retention metadata.
        public init(state: AllstarrKeepState, progress: Double?) {
            self.state = state
            self.progress = progress
        }
    }

    /// The effective recording match and the layer that selected it.
    public struct Match: Hashable, Sendable {
        public var state: String
        public var confidence: Double?
        public var authority: String

        /// Creates a match summary, preserving server state and authority values.
        public init(state: String, confidence: Double?, authority: String) {
            self.state = state
            self.confidence = confidence
            self.authority = authority
        }
    }

    /// Stored availability; a pin can exist before its content is available.
    public struct Lyrics: Hashable, Sendable {
        public var available: Bool
        public var format: AllstarrLyricsFormat?
        public var source: String?

        /// Creates a stored lyrics summary.
        public init(available: Bool, format: AllstarrLyricsFormat?, source: String?) {
            self.available = available
            self.format = format
            self.source = source
        }
    }
}

/// The actual serving route and delivered audio for one playback occurrence.
public struct PlaybackFacts: Hashable, Sendable {
    public var provider: AllstarrProvider?
    public var accountScope: String?
    public var cached: Bool
    public var delivered: AllstarrAudioFacts?
    public var routeReason: String?
    public var itemId: String?
    public var startedAt: Date

    /// Creates playback metadata; own-library playback has no provider.
    public init(
        provider: AllstarrProvider?, accountScope: String?, cached: Bool,
        delivered: AllstarrAudioFacts?, routeReason: String?, itemId: String?, startedAt: Date
    ) {
        self.provider = provider
        self.accountScope = accountScope
        self.cached = cached
        self.delivered = delivered
        self.routeReason = routeReason
        self.itemId = itemId
        self.startedAt = startedAt
    }
}

/// Opaque personal and household stamps to copy unchanged into a lyrics write.
public struct AllstarrLyricsRevision: Codable, Hashable, Sendable {
    public var personal: Stamp?
    public var household: Stamp?

    /// Creates a revision snapshot, including absent layers.
    public init(personal: Stamp?, household: Stamp?) {
        self.personal = personal
        self.household = household
    }

    /// An opaque identifier and numeric revision belonging to one layer.
    public struct Stamp: Codable, Hashable, Sendable {
        public var id: String
        public var revision: Int64

        /// Creates a stamp returned by the server.
        public init(id: String, revision: Int64) {
            self.id = id
            self.revision = revision
        }
    }
}

/// A candidate lyrics source with a short stored preview.
public struct AllstarrLyricsSource: Identifiable, Hashable, Sendable {
    public var id: String
    public var format: AllstarrLyricsFormat?
    public var preview: String?
    /// The server's relative score for this recording, from zero to one when scored.
    public var score: Double?
    /// The server's position among ready, scored candidates, starting at one.
    public var rank: Int?
    /// Machine-readable scoring facts, including values introduced by newer servers.
    public var reasons: [String]?

    /// Creates a source, retaining unavailable candidates with nil content.
    public init(
        id: String, format: AllstarrLyricsFormat?, preview: String?,
        score: Double? = nil, rank: Int? = nil, reasons: [String]? = nil
    ) {
        self.id = id
        self.format = format
        self.preview = preview
        self.score = score
        self.rank = rank
        self.reasons = reasons
    }
}

/// How far the server got with one lyrics candidate.
public enum AllstarrLyricsSourceState: String, Hashable, Sendable {
    /// The server holds this candidate's lyrics.
    case ready
    /// The server is still fetching them.
    case pending
    /// The provider had no lyrics for this recording.
    case unavailable
}

/// A lyrics candidate with optional recording metadata from version-capable servers.
public struct AllstarrLyricsVersionSource: Identifiable, Hashable, Sendable {
    /// The opaque version identifier to pass unchanged when fetching or pinning lyrics.
    public let id: String
    /// The candidate's timing format, when known.
    public let format: AllstarrLyricsFormat?
    /// A short excerpt available before the full lyrics load.
    public let preview: String?
    /// The provider shared by this candidate's sibling versions.
    public let providerId: String?
    /// The provider's display name.
    public let providerName: String?
    /// The candidate recording's title.
    public let title: String?
    /// The candidate recording's artist.
    public let artist: String?
    /// The candidate recording's album.
    public let album: String?
    /// The candidate recording's length in seconds.
    public let duration: TimeInterval?
    /// The server's relative score for this recording, from zero to one when scored.
    public let score: Double?
    /// The server's position among ready, scored candidates, starting at one.
    public let rank: Int?
    /// Machine-readable scoring facts, including values introduced by newer servers.
    public let reasons: [String]?
    /// Whether the server has this candidate's lyrics; nil from older servers and for unknown states.
    public let state: AllstarrLyricsSourceState?

    /// Creates a candidate, preserving metadata and optional ranking from the server.
    public init(
        id: String, format: AllstarrLyricsFormat?, preview: String?,
        providerId: String?, providerName: String?, title: String?, artist: String?, album: String?,
        duration: TimeInterval?, score: Double? = nil, rank: Int? = nil, reasons: [String]? = nil,
        state: AllstarrLyricsSourceState? = nil
    ) {
        self.id = id
        self.format = format
        self.preview = preview
        self.providerId = providerId
        self.providerName = providerName
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.score = score
        self.rank = rank
        self.reasons = reasons
        self.state = state
    }
}

/// The chosen source and whether selection was personal, household, or automatic.
public struct AllstarrLyricsChosen: Hashable, Sendable {
    public var sourceId: String
    public var layer: String

    /// Creates the effective lyrics choice.
    public init(sourceId: String, layer: String) {
        self.sourceId = sourceId
        self.layer = layer
    }
}

/// A source review or write result with the revision required for the next write.
public struct AllstarrLyricsSources: Hashable, Sendable {
    public var sources: [AllstarrLyricsSource]
    public var chosen: AllstarrLyricsChosen?
    public var revision: AllstarrLyricsRevision

    /// Creates a review; write results contain an empty candidate list.
    public init(sources: [AllstarrLyricsSource], chosen: AllstarrLyricsChosen?, revision: AllstarrLyricsRevision) {
        self.sources = sources
        self.chosen = chosen
        self.revision = revision
    }
}

/// A saved candidate for correcting a song's recording match.
public struct AllstarrMatchCandidate: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String?
    public var artist: String?
    public var album: String?
    public var duration: TimeInterval?
    public var isrc: String?
    public var provider: AllstarrProvider
    public var isExternal: Bool
    public var confidence: Double?
    public var reasons: [String]

    /// Creates a candidate from stored matching evidence.
    public init(
        id: String, title: String?, artist: String?, album: String?, duration: TimeInterval?,
        isrc: String?, provider: AllstarrProvider, isExternal: Bool, confidence: Double?, reasons: [String]
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.isrc = isrc
        self.provider = provider
        self.isExternal = isExternal
        self.confidence = confidence
        self.reasons = reasons
    }
}

/// The effective match, its candidates, and an opaque revision for personal writes.
public struct AllstarrMatch: Hashable, Sendable {
    public var state: String
    public var confidence: Double?
    public var authority: String
    public var current: AllstarrMatchCandidate?
    public var candidates: [AllstarrMatchCandidate]
    public var revision: String

    /// Creates a complete match review.
    public init(
        state: String, confidence: Double?, authority: String, current: AllstarrMatchCandidate?,
        candidates: [AllstarrMatchCandidate], revision: String
    ) {
        self.state = state
        self.confidence = confidence
        self.authority = authority
        self.current = current
        self.candidates = candidates
        self.revision = revision
    }
}

/// The problem categories accepted by the personal reporting endpoint.
public enum AllstarrReportKind: String, CaseIterable, Sendable {
    case wrongSong = "wrong-song"
    case wrongLyrics = "wrong-lyrics"
    case wontPlay = "wont-play"
    case badQuality = "bad-quality"
    case wrongInfo = "wrong-info"
    case other
}

/// A stored personal mix; reading it never generates or refreshes its songs.
public struct AllstarrMix: Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: String
    public var name: String
    public var description: String
    public var state: State
    public var itemCount: Int
    public var duration: TimeInterval
    public var updatedAt: Date?
    public var coverURL: URL?
    public var inApps: Bool
    public var playlistId: String?
    /// Up to four distinct song covers, in mix order (newer servers); nil when the server doesn't send them.
    public var artworkURLs: [URL]?
    /// The For You section, such as "madeForYou" or "yourServices"; nil on older servers.
    public var section: String?
    /// The connected service's provider id for a discovered feed.
    public var source: String?
    /// The playlist or feed's identifier at its source service.
    public var sourcePlaylistId: String?

    /// Creates a mix summary with duration in seconds.
    public init(
        id: String, kind: String, name: String, description: String, state: State,
        itemCount: Int, duration: TimeInterval, updatedAt: Date?, coverURL: URL?, inApps: Bool, playlistId: String?,
        artworkURLs: [URL]? = nil, section: String? = nil, source: String? = nil, sourcePlaylistId: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.description = description
        self.state = state
        self.itemCount = itemCount
        self.duration = duration
        self.updatedAt = updatedAt
        self.coverURL = coverURL
        self.inApps = inApps
        self.playlistId = playlistId
        self.artworkURLs = artworkURLs
        self.section = section
        self.source = source
        self.sourcePlaylistId = sourcePlaylistId
    }

    /// The rendered cover, listed song artwork, or songs that still need loading.
    public enum ArtworkSource: Hashable, Sendable {
        /// The server-rendered cover, including its version query.
        case cover(URL)
        /// Distinct song covers in mix order.
        case mosaic([URL])
        /// Song artwork must be loaded from the mix's items.
        case items
    }

    /// Prefers the server's versioned cover, falling back to song artwork if that cover failed.
    public func artworkSource(coverFailed: Bool = false) -> ArtworkSource {
        if let coverURL, !coverFailed { return .cover(coverURL) }
        var seen: Set<URL> = []
        let covers = Array((artworkURLs ?? []).filter { seen.insert($0).inserted }.prefix(4))
        return covers.isEmpty ? .items : .mosaic(covers)
    }

    /// Readiness of a stored mix.
    public enum State: String, Hashable, Sendable {
        case ready, empty, building
        case needsListening = "needs-listening"
    }
}

/// A stored mix or a playlist allstarr syncs that holds songs from an album. Playlists the
/// listener made in Jellyfin itself aren't included.
public struct AllstarrAppearance: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case mix, playlist
    }

    public var kind: Kind
    /// The mix's identifier, or the playlist's Jellyfin playlist identifier.
    public var id: String
    public var title: String
    /// Where a playlist comes from ("From Spotify"), or the mix's label.
    public var subtitle: String?
    public var coverURL: URL?
    /// How many of the album's songs it holds.
    public var songCount: Int
    /// The Jellyfin playlist; for a mix, set only once it's saved into the listener's apps.
    public var playlistId: String?

    /// Creates an appearance with an authenticated cover URL.
    public init(
        kind: Kind, id: String, title: String, subtitle: String?, coverURL: URL?, songCount: Int, playlistId: String?
    ) {
        self.kind = kind
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.coverURL = coverURL
        self.songCount = songCount
        self.playlistId = playlistId
    }
}

/// An album like another, picked by allstarr from the library or one of the listener's services.
public struct AllstarrSimilarAlbum: Identifiable, Hashable, Sendable {
    public var id: String { album.id }
    /// Service albums have `ext-` identifiers that open and play through allstarr.
    public var album: AlbumSummary
    public var artistId: String?
    /// "library", or the service the album comes from.
    public var source: String
    public var isExternal: Bool
    /// The source's mark; library albums carry the library server's.
    public var provider: AllstarrProvider?

    /// Creates a pick, preserving the server's source.
    public init(album: AlbumSummary, artistId: String?, source: String, isExternal: Bool, provider: AllstarrProvider?) {
        self.album = album
        self.artistId = artistId
        self.source = source
        self.isExternal = isExternal
        self.provider = provider
    }

    /// Whether the album is already in the listener's library, so it needs no source badge.
    public var isFromLibrary: Bool { source == "library" }
}

/// An artist in the release inbox or the listener's follows.
public struct AllstarrReleaseArtist: Hashable, Sendable {
    public var artistId: String?
    public var name: String
    /// The artist's picture, resolved against the library or allstarr server.
    public var imageURL: URL?

    /// Creates an artist; older stored entries can have no recoverable identifier.
    public init(artistId: String?, name: String, imageURL: URL? = nil) {
        self.artistId = artistId
        self.name = name
        self.imageURL = imageURL
    }
}

/// A release in the listener's stored inbox.
public struct AllstarrRelease: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var kind: String
    /// The server's date string, preserving its original precision.
    public var date: String?
    public var artist: AllstarrReleaseArtist
    public var albumId: String
    public var coverURL: URL?

    /// Creates a stored release summary.
    public init(
        id: String, title: String, kind: String, date: String?, artist: AllstarrReleaseArtist, albumId: String,
        coverURL: URL?
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.date = date
        self.artist = artist
        self.albumId = albumId
        self.coverURL = coverURL
    }
}

/// One best matching line per song from lyrics already stored on the server.
public struct LyricSearchHit: Identifiable, Hashable, Sendable {
    public var id: String { itemId }
    public var itemId: String
    public var title: String
    public var artist: String
    public var album: String?
    public var albumId: String?
    public var isExternal: Bool
    public var text: String
    public var startMs: Int64?
    public var endMs: Int64?
    public var before: String?
    public var after: String?
    /// Whether the stored line has timing; nil preserves lookup behavior for older servers.
    public var synced: Bool?
    /// UTF-16 ranges within `text`, suitable for attributed-string highlighting.
    public var highlights: [NSRange]
    /// The same within `before` and `after`, for a phrase that begins or ends on the neighbouring line.
    public var highlightsBefore: [NSRange] = []
    public var highlightsAfter: [NSRange] = []
    public var score: Double
    public var source: Source

    /// Creates a lyric search hit without converting its UTF-16 offsets.
    public init(
        itemId: String, title: String, artist: String, album: String?, albumId: String?, isExternal: Bool,
        text: String, startMs: Int64?, endMs: Int64?, before: String?, after: String?, synced: Bool? = nil,
        highlights: [NSRange], score: Double, source: Source
    ) {
        self.itemId = itemId
        self.title = title
        self.artist = artist
        self.album = album
        self.albumId = albumId
        self.isExternal = isExternal
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
        self.before = before
        self.after = after
        self.synced = synced
        self.highlights = highlights
        self.score = score
        self.source = source
    }

    /// The stored source that supplied the matching lyrics.
    public struct Source: Hashable, Sendable {
        public var id: String
        public var name: String

        /// Creates lyric source attribution.
        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }
}

/// Personal change hints. Resync requests a fresh read after every connection's ready frame.
public enum AllstarrEvent: Hashable, Sendable {
    case resync
    case keepUpdated(itemId: String, state: AllstarrKeepState, progress: Double?)
    case matchUpdated(itemId: String, state: String)
    case lyricsUpdated(itemId: String, revision: AllstarrLyricsRevision)
    /// A mix changed; `playlistId` is the Jellyfin playlist it's published as, so its open page can refresh too.
    case mixUpdated(mixId: String, playlistId: String? = nil)
    case releasesUpdated(count: Int)
    case playbackUpdated(itemId: String)
    /// A streamed song's loudness was measured (allstarr, once it holds the whole file): its correction in dB at the
    /// library's reference, for a song that had none.
    case trackLoudnessUpdated(itemId: String, trackGain: Float)
    /// A library add moved on: its state, how far it's got, and once the item is in, its library id.
    /// `id` is the add's; `itemId` is the streaming song or album, which for an album add can be one of its songs.
    case libraryAdditionUpdated(
        id: String, itemId: String, state: AllstarrLibraryState.State, progress: Double? = nil,
        libraryItemId: String? = nil, reason: String? = nil, steps: AllstarrAdditionSteps? = nil
    )
    /// A request for the library was approved, declined or otherwise moved on.
    case libraryRequestUpdated(id: String, itemId: String, state: AllstarrLibraryState.State)
    /// One of the listener's preferences changed somewhere, such as `libraries` (their choice of music
    /// libraries); it is to be read again.
    case preferencesUpdated(field: String)
}

/// What a library add says about itself beyond its state (allstarr session feature `additionSteps`): what it is and
/// which step it is at, enough for a notice in an app that didn't start it. Every part is optional; an older server
/// sends none.
public struct AllstarrAdditionSteps: Hashable, Sendable {
    /// The steps of an add, in the server's names and order.
    public enum Step: String, Hashable, Sendable {
        case fetching, checking, lyrics, tagging, loudness, placing, scanning
    }

    /// The song's title, or the album's for an album add.
    public var title: String?
    public var artist: String?
    /// What is happening now. `scanning` goes with a finished add whose file the media server hasn't shown yet.
    public var step: Step?
    /// With an add that needs a look, the step it stopped at.
    public var heldAt: Step?
    public var stepsDone: Int?
    public var stepsTotal: Int?
    /// For an add of several songs, how many are in the library.
    public var itemsDone: Int?
    public var itemsTotal: Int?
    public var unit: AllstarrLibraryUnit?
    /// With `fetching`, when the next song's download starts: downloads take turns on each service account, so a
    /// large add can wait minutes or, past the account's daily ceiling, until the next day.
    public var waitingUntil: Date?

    public init(
        title: String? = nil, artist: String? = nil, step: Step? = nil, heldAt: Step? = nil,
        stepsDone: Int? = nil, stepsTotal: Int? = nil, itemsDone: Int? = nil, itemsTotal: Int? = nil,
        unit: AllstarrLibraryUnit? = nil, waitingUntil: Date? = nil
    ) {
        self.waitingUntil = waitingUntil
        self.title = title
        self.artist = artist
        self.step = step
        self.heldAt = heldAt
        self.stepsDone = stepsDone
        self.stepsTotal = stepsTotal
        self.itemsDone = itemsDone
        self.itemsTotal = itemsTotal
        self.unit = unit
    }
}

/// One moment of a library add, as the app is told of it: what a notice about the add is drawn from.
public struct AllstarrAdditionUpdate: Hashable, Sendable {
    public var id: String
    public var itemId: String
    public var state: AllstarrLibraryState.State
    public var libraryItemId: String?
    /// The server's sentence for the listener: what is being done, or what was found.
    public var reason: String?
    public var steps: AllstarrAdditionSteps

    /// Still being added, or in place and not shown by the media server yet: more is to come.
    public var isOnItsWay: Bool {
        state == .adding || state == .added && libraryItemId == nil && steps.step == .scanning
    }

    public init(
        id: String, itemId: String, state: AllstarrLibraryState.State, libraryItemId: String? = nil,
        reason: String? = nil, steps: AllstarrAdditionSteps = AllstarrAdditionSteps()
    ) {
        self.id = id
        self.itemId = itemId
        self.state = state
        self.libraryItemId = libraryItemId
        self.reason = reason
        self.steps = steps
    }
}
