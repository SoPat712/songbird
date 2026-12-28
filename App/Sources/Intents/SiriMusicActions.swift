import AppIntents
import Foundation
import MediaIntents
import MediaPlayer
import PlaybackEngine
import ServerKit
import SongbirdModels

// The music actions of iOS 27, which Siri uses by what they mean and not by phrases an app has to teach it. They answer
// through `SiriMediaLibrary`, as SiriKit's requests do (`SiriMediaIntents.swift`), which stay for iOS 26. Pausing,
// skipping and the volume are Siri's own, for whatever is playing.

// MARK: What can be played

@available(iOS 27.0, *)
@AppEntity(schema: .audio.artist)
struct ArtistEntity {
    static let defaultQuery = SiriMediaEntityQuery<ArtistEntity>()

    let id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

@available(iOS 27.0, *)
@AppEntity(schema: .audio.album)
struct AlbumEntity {
    static let defaultQuery = SiriMediaEntityQuery<AlbumEntity>()

    let id: String
    var title: String
    var artistName: String
    var artists: [ArtistEntity]
    var universalProductCode: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artistName)")
    }

    init(id: String, title: String, artistName: String) {
        self.id = id
        self.title = title
        self.artistName = artistName
        artists = []
    }
}

@available(iOS 27.0, *)
@AppEntity(schema: .audio.song)
struct SongEntity {
    static let defaultQuery = SiriMediaEntityQuery<SongEntity>()

    let id: String
    var title: String
    var artistName: String
    var composerName: String?
    var albumTitle: String?
    var artists: [ArtistEntity]
    var album: AlbumEntity?
    var composers: [ArtistEntity]
    var internationalStandardRecordingCode: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artistName)")
    }

    init(_ item: SiriMediaItem) {
        let artist = item.artist ?? ""
        id = item.identifier.rawValue
        title = item.title
        artistName = artist
        albumTitle = item.album
        artists = item.artistID.map { [ArtistEntity(id: SiriMediaIdentifier.artist($0).rawValue, name: artist)] } ?? []
        composers = []
        if let albumID = item.albumID, let title = item.album {
            album = AlbumEntity(id: SiriMediaIdentifier.album(albumID).rawValue, title: title, artistName: artist)
        }
    }
}

/// Whose playlist it is. Songbird's lists don't say.
@available(iOS 27.0, *)
@UnionValue
enum PlaylistOwner {
    case person(IntentPerson)
    case name(String)
}

@available(iOS 27.0, *)
@AppEntity(schema: .audio.playlist)
struct PlaylistEntity {
    static let defaultQuery = PlaylistEntityQuery()

    let id: String
    var title: String
    var owner: PlaylistOwner?
    // Apple's definition asks for exactly these types.
    // swiftlint:disable discouraged_optional_boolean
    var createdByMe: Bool?
    var curatedForMe: Bool?
    // swiftlint:enable discouraged_optional_boolean

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }

    init(_ item: SiriMediaItem) {
        id = item.identifier.rawValue
        title = item.title
    }
}

/// Songs that aren't an album or a playlist: a genre, the favorites, the whole library.
@available(iOS 27.0, *)
@AppEntity(schema: .audio.songCollection)
struct SongCollectionEntity {
    static let defaultQuery = SiriMediaEntityQuery<SongCollectionEntity>()

    let id: String
    var title: String?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title ?? "")") }

    init(_ item: SiriMediaItem) {
        id = item.identifier.rawValue
        title = item.title
    }
}

@available(iOS 27.0, *)
@UnionValue
enum SiriAudioItem {
    case song(SongEntity)
    case album(AlbumEntity)
    case artist(ArtistEntity)
    case playlist(PlaylistEntity)
    case songCollection(SongCollectionEntity)

    init(_ item: SiriMediaItem) {
        self =
            switch item.identifier {
            case .media(.song): .song(SongEntity(item))
            case .media(.album):
                .album(AlbumEntity(id: item.identifier.rawValue, title: item.title, artistName: item.artist ?? ""))
            case .media(.artist): .artist(ArtistEntity(id: item.identifier.rawValue, name: item.title))
            case .media(.playlist): .playlist(PlaylistEntity(item))
            case .yourMusic, .favorites, .media(.genre), .media(.library), .media(.resume):
                .songCollection(SongCollectionEntity(item))
            }
    }

    func identifier() throws -> SiriPlayIdentifier {
        let id =
            switch self {
            case .song(let song): song.id
            case .album(let album): album.id
            case .artist(let artist): artist.id
            case .playlist(let playlist): playlist.id
            case .songCollection(let songs): songs.id
            }
        guard let identifier = SiriPlayIdentifier(id) else { throw PlaybackIntentError.empty }
        return identifier
    }
}

// MARK: Finding it

/// An entity named again from the identifier Siri kept.
@available(iOS 27.0, *)
protocol SiriMediaEntity: AppEntity where ID == String {
    static func entity(_ item: SiriAudioItem) -> Self?
}

@available(iOS 27.0, *)
extension ArtistEntity: SiriMediaEntity {
    static func entity(_ item: SiriAudioItem) -> ArtistEntity? {
        if case .artist(let artist) = item { artist } else { nil }
    }
}

@available(iOS 27.0, *)
extension AlbumEntity: SiriMediaEntity {
    static func entity(_ item: SiriAudioItem) -> AlbumEntity? {
        if case .album(let album) = item { album } else { nil }
    }
}

@available(iOS 27.0, *)
extension SongEntity: SiriMediaEntity {
    static func entity(_ item: SiriAudioItem) -> SongEntity? {
        if case .song(let song) = item { song } else { nil }
    }
}

@available(iOS 27.0, *)
extension SongCollectionEntity: SiriMediaEntity {
    static func entity(_ item: SiriAudioItem) -> SongCollectionEntity? {
        if case .songCollection(let songs) = item { songs } else { nil }
    }
}

@available(iOS 27.0, *)
struct SiriMediaEntityQuery<Entity: SiriMediaEntity>: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [Entity] {
        await SiriMediaLibrary.shared.items(for: identifiers).compactMap { Entity.entity(SiriAudioItem($0)) }
    }
}

/// Playlists are asked for by name too: "add this to my gym playlist".
@available(iOS 27.0, *)
struct PlaylistEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
        await SiriMediaLibrary.shared.items(for: identifiers).map(PlaylistEntity.init)
    }

    func entities(matching string: String) async throws -> [PlaylistEntity] {
        await SiriMediaLibrary.shared.playlists(matching: string).map(PlaylistEntity.init)
    }

    func suggestedEntities() async throws -> [PlaylistEntity] {
        await SiriMediaLibrary.shared.playlists().map(PlaylistEntity.init)
    }
}

/// Finds what someone asked Siri to play. Searching here rather than handing the library to the system's index keeps the
/// services' songs findable, and finds what was added a minute ago.
@available(iOS 27.0, *)
struct SiriAudioSearchQuery: IntentValueQuery {
    func values(for search: AudioSearch) async throws -> [SiriAudioItem] {
        let found: Swift.Result<SiriMediaItem, SiriMediaFailure>
        switch search.criteria {
        case .searchQuery(let words):
            found = await SiriMediaLibrary.shared.resolveSpoken(words)
        case .unspecified:
            // "Play some music": the queue that waits, or the library shuffled.
            found = await SiriMediaLibrary.shared.resolvePlay(SiriMediaQuery())
        case .url:
            // Songbird has no links of its own to its songs.
            return []
        @unknown default:
            return []
        }
        switch found {
        case .success(let item): return [SiriAudioItem(item)]
        case .failure(.notFound), .failure(.unsupported): return []
        case .failure(let failure): throw PlaybackIntentError(failure)
        }
    }
}

// MARK: Doing it

@available(iOS 27.0, *)
@AppEnum(schema: .audio.playbackAttributes)
enum SiriPlaybackAttribute: String {
    case shuffle
    case `repeat`

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .shuffle: "Shuffle", .repeat: "Repeat",
    ]
}

@available(iOS 27.0, *)
@AppEnum(schema: .audio.queueInsertionLocation)
enum SiriQueueInsertion: String {
    case next
    case tail

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .next: "Play Next", .tail: "Play Last",
    ]
}

@available(iOS 27.0, *)
@AppEnum(schema: .audio.affinityState)
enum SiriAffinity: String {
    case like
    case dislike
    case unset

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .like: "Favorite", .dislike: "Unfavorite", .unset: "Unfavorite",
    ]
}

@available(iOS 27.0, *)
@AppIntent(schema: .audio.playAudio)
struct PlayAudioIntent: AudioPlaybackIntent {
    var audioEntity: SiriAudioItem
    var playbackAttributes: Set<SiriPlaybackAttribute>
    var queueLocation: SiriQueueInsertion?

    @MainActor
    func perform() async throws -> some IntentResult {
        let item = try audioEntity.identifier()
        let location: SiriQueueLocation =
            switch queueLocation {
            case .next: .next
            case .tail: .later
            case nil: .now
            }
        // One song repeats itself; a list goes round.
        let repeats: SiriRepeat = if case .media(.song) = item { .one } else { .all }
        let request = SiriPlayRequest(
            items: [item], query: nil, location: location,
            shuffle: playbackAttributes.contains(.shuffle) ? true : nil,
            repeatMode: playbackAttributes.contains(.repeat) ? repeats : .unspecified)
        try await SiriMediaLibrary.shared.play(request).orThrow()
        return .result()
    }
}

@available(iOS 27.0, *)
@AppIntent(schema: .audio.addToPlaylist)
struct AddAudioToPlaylistIntent {
    var audioEntity: SiriAudioItem
    var playlist: PlaylistEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let list = SiriPlayIdentifier(playlist.id) else { throw PlaybackIntentError.empty }
        try await SiriMediaLibrary.shared.add(audioEntity.identifier(), toPlaylist: list).orThrow()
        return .result()
    }
}

@available(iOS 27.0, *)
@AppIntent(schema: .audio.addToLibrary)
struct AddAudioToLibraryIntent {
    var audioEntity: SiriAudioItem

    @MainActor
    func perform() async throws -> some IntentResult {
        try await SiriMediaLibrary.shared.addToLibrary(audioEntity.identifier()).orThrow()
        return .result()
    }
}

@available(iOS 27.0, *)
@AppIntent(schema: .audio.updateAudioAffinity)
struct UpdateAudioAffinityIntent {
    var affinityState: SiriAffinity
    var target: SiriAudioItem

    @MainActor
    func perform() async throws -> some IntentResult {
        guard case .media(let media) = try target.identifier() else { throw PlaybackIntentError.unsupported }
        try await SiriMediaLibrary.shared.setAffinity(liked: affinityState == .like, song: media).orThrow()
        return .result()
    }
}

/// "Start a station from this song."
@available(iOS 27.0, *)
@AppIntent(schema: .audio.createStation)
struct CreateStationIntent: AudioPlaybackIntent {
    @MainActor
    func perform() async throws -> some IntentResult {
        try await SiriMediaLibrary.shared.startStation().orThrow()
        return .result()
    }
}

extension PlaybackIntentError {
    init(_ failure: SiriMediaFailure) {
        self =
            switch failure {
            case .signedOut: .signedOut
            case .unavailable: .offline
            case .notFound: .empty
            case .unsupported: .unsupported
            }
    }
}

extension Result where Failure == SiriMediaFailure {
    /// The value, or the sentence Siri says about the failure.
    fileprivate func orThrow() throws -> Success {
        try mapError { PlaybackIntentError($0) }.get()
    }
}

// MARK: The playing song

@available(iOS 27.0, *)
enum SiriNowPlaying {
    /// Tells iOS which song, album and artist is playing, most exact first, so "this" in a request is that song.
    @MainActor
    static func start() {
        NowPlayingCenter.siriIdentifiers = { track in
            var identifiers = [
                EntityIdentifier(for: SongEntity.self, identifier: SiriMediaIdentifier.song(track.id).rawValue)
            ]
            if let id = track.albumId {
                identifiers.append(
                    EntityIdentifier(for: AlbumEntity.self, identifier: SiriMediaIdentifier.album(id).rawValue))
            }
            if let id = track.artistId {
                identifiers.append(
                    EntityIdentifier(for: ArtistEntity.self, identifier: SiriMediaIdentifier.artist(id).rawValue))
            }
            return identifiers.compactMap(MPAppEntityIdentifier.init(entityIdentifier:))
        }
    }
}
