import Foundation
import Intents
import ServerKit

// SiriKit's media requests, handled in the app. Resolution finds what was asked for, play requests
// return `.handleInApp`, and the app delegate starts playback, as Apple's media intents expect. The handlers
// copy everything out of SiriKit's objects before reaching the main actor.

/// "Play …", "Shuffle …", "Play … next".
final class SiriPlayMediaHandler: NSObject, INPlayMediaIntentHandling {
    func resolveMediaItems(for intent: INPlayMediaIntent) async -> [INPlayMediaMediaItemResolutionResult] {
        if intent.mediaSearch?.reference != .currentlyPlaying,
            let known = SiriIntentMedia.resolvedItems(intent.mediaItems, allowingCollections: true)
        {
            return INPlayMediaMediaItemResolutionResult.successes(with: known)
        }
        guard let query = SiriIntentMedia.query(intent.mediaSearch) else {
            return [.unsupported(forReason: .unsupportedMediaType)]
        }
        switch await SiriMediaLibrary.shared.resolvePlay(query) {
        case .success(let item):
            return INPlayMediaMediaItemResolutionResult.successes(with: [item.mediaItem])
        case .failure(let failure):
            return [failure.playResolution]
        }
    }

    func handle(intent: INPlayMediaIntent) async -> INPlayMediaIntentResponse {
        INPlayMediaIntentResponse(code: .handleInApp, userActivity: nil)
    }

    /// Starts playback when the system hands the request back to the app delegate.
    @MainActor
    static func play(_ request: SiriPlayRequest) async -> INPlayMediaIntentResponse {
        let result = await SiriMediaLibrary.shared.play(request)
        let code: INPlayMediaIntentResponseCode =
            switch result {
            case .success: .success
            case .failure(.signedOut): .failureRequiringAppLaunch
            case .failure(.unsupported): .failureUnknownMediaType
            case .failure(.notFound), .failure(.unavailable): .failure
            }
        return INPlayMediaIntentResponse(code: code, userActivity: nil)
    }
}

/// "I like this song", "I don't like this", "Love <song>".
final class SiriMediaAffinityHandler: NSObject, INUpdateMediaAffinityIntentHandling {
    func resolveMediaItems(
        for intent: INUpdateMediaAffinityIntent
    ) async -> [INUpdateMediaAffinityMediaItemResolutionResult] {
        if let known = SiriIntentMedia.resolvedItems(intent.mediaItems) {
            return INUpdateMediaAffinityMediaItemResolutionResult.successes(with: known)
        }
        guard let query = SiriIntentMedia.query(intent.mediaSearch) else {
            return [.unsupported(forReason: .unsupportedMediaType)]
        }
        switch await SiriMediaLibrary.shared.resolveSong(query) {
        case .success(let item):
            return INUpdateMediaAffinityMediaItemResolutionResult.successes(with: [item.mediaItem])
        case .failure(let failure):
            return [failure.affinityResolution]
        }
    }

    func resolveAffinityType(for intent: INUpdateMediaAffinityIntent) async -> INMediaAffinityTypeResolutionResult {
        .success(with: intent.affinityType == .dislike ? .dislike : .like)
    }

    func handle(intent: INUpdateMediaAffinityIntent) async -> INUpdateMediaAffinityIntentResponse {
        let song = intent.mediaItems?.first.flatMap { SiriMediaIdentifier($0.identifier) }
        let result = await SiriMediaLibrary.shared.setAffinity(liked: intent.affinityType != .dislike, song: song)
        let code: INUpdateMediaAffinityIntentResponseCode =
            switch result {
            case .success: .success
            case .failure(.signedOut): .failureRequiringAppLaunch
            case .failure: .failure
            }
        return INUpdateMediaAffinityIntentResponse(code: code, userActivity: nil)
    }
}

/// "Add this to <playlist>".
final class SiriAddMediaHandler: NSObject, INAddMediaIntentHandling {
    func resolveMediaItems(for intent: INAddMediaIntent) async -> [INAddMediaMediaItemResolutionResult] {
        if let known = SiriIntentMedia.resolvedItems(intent.mediaItems) {
            return INAddMediaMediaItemResolutionResult.successes(with: known)
        }
        guard let query = SiriIntentMedia.query(intent.mediaSearch) else {
            return [.unsupported(forReason: .unsupportedMediaType)]
        }
        switch await SiriMediaLibrary.shared.resolveSong(query) {
        case .success(let item):
            return INAddMediaMediaItemResolutionResult.successes(with: [item.mediaItem])
        case .failure(let failure):
            return [failure.addResolution]
        }
    }

    func resolveMediaDestination(for intent: INAddMediaIntent) async -> INAddMediaMediaDestinationResolutionResult {
        typealias Resolution = INAddMediaMediaDestinationResolutionResult
        guard let destination = intent.mediaDestination else {
            return Resolution(mediaDestinationResolutionResult: .needsValue())
        }
        // Only playlists: Songbird's library is the server's, and saving a song is "I like this".
        guard case .playlist(let name) = destination else {
            return Resolution(mediaDestinationResolutionResult: .unsupported())
        }
        switch await SiriMediaLibrary.shared.resolvePlaylist(named: name) {
        case .success(.one(let playlist)):
            return Resolution(mediaDestinationResolutionResult: .success(with: .playlist(playlist.name)))
        case .success(.several(let playlists)):
            return Resolution(
                mediaDestinationResolutionResult: .disambiguation(with: playlists.map { .playlist($0.name) }))
        case .success(.missing), .failure(.notFound):
            return .unsupported(forReason: .playlistNameNotFound)
        case .failure:
            return Resolution(mediaDestinationResolutionResult: .unsupported())
        }
    }

    func handle(intent: INAddMediaIntent) async -> INAddMediaIntentResponse {
        guard let name = intent.mediaDestination?.playlistName else {
            return INAddMediaIntentResponse(code: .failure, userActivity: nil)
        }
        let song = intent.mediaItems?.first.flatMap { SiriMediaIdentifier($0.identifier) }
        let result = await SiriMediaLibrary.shared.add(song: song, toPlaylistNamed: name)
        let code: INAddMediaIntentResponseCode =
            switch result {
            case .success: .success
            case .failure(.signedOut): .failureRequiringAppLaunch
            case .failure: .failure
            }
        return INAddMediaIntentResponse(code: code, userActivity: nil)
    }
}

/// Copies SiriKit's media values into Songbird's own, which also build and test on macOS.
enum SiriIntentMedia {
    static func playRequest(_ intent: INPlayMediaIntent) -> SiriPlayRequest {
        SiriPlayRequest(
            items: (intent.mediaItems ?? []).compactMap { SiriPlayIdentifier($0.identifier) },
            query: query(intent.mediaSearch),
            location: location(intent.playbackQueueLocation),
            shuffle: intent.playShuffled,
            repeatMode: repeatMode(intent.playbackRepeatMode),
            resumePlayback: intent.resumePlayback
        )
    }

    /// Items resolved earlier, passed back by Siri; nil when any isn't one of Songbird's.
    static func resolvedItems(_ items: [INMediaItem]?, allowingCollections: Bool = false) -> [INMediaItem]? {
        guard let items, !items.isEmpty,
            items.allSatisfy({
                allowingCollections
                    ? SiriPlayIdentifier($0.identifier) != nil : SiriMediaIdentifier($0.identifier) != nil
            })
        else { return nil }
        return items
    }

    /// Nil for media Songbird doesn't play: podcasts, audiobooks, radio stations and video.
    static func query(_ search: INMediaSearch?) -> SiriMediaQuery? {
        guard let search else { return SiriMediaQuery() }
        let kind: SiriMediaQuery.Kind
        switch search.mediaType {
        case .unknown, .music: kind = .unspecified
        case .song: kind = .song
        case .album: kind = .album
        case .artist: kind = .artist
        case .playlist: kind = .playlist
        case .genre: kind = .genre
        default: return nil
        }
        return SiriMediaQuery(
            kind: kind, name: search.mediaName, artist: search.artistName, album: search.albumName,
            genres: search.genreNames ?? [], meansNowPlaying: search.reference == .currentlyPlaying
        )
    }

    static func location(_ location: INPlaybackQueueLocation) -> SiriQueueLocation {
        switch location {
        case .now: .now
        case .next: .next
        case .later: .later
        default: .unspecified
        }
    }

    static func repeatMode(_ mode: INPlaybackRepeatMode) -> SiriRepeat {
        switch mode {
        case .none: .off
        case .all: .all
        case .one: .one
        default: .unspecified
        }
    }
}

extension SiriMediaItem {
    fileprivate var mediaItem: INMediaItem {
        let type: INMediaItemType =
            switch identifier {
            case .yourMusic, .media(.library): .music
            case .favorites, .media(.playlist): .playlist
            case .media(.song), .media(.resume): .song
            case .media(.album): .album
            case .media(.artist): .artist
            case .media(.genre): .genre
            }
        return INMediaItem(identifier: identifier.rawValue, title: title, type: type, artwork: nil, artist: artist)
    }
}

// Nothing found is a plain "unsupported", which each intent's own result type wraps.
extension SiriMediaFailure {
    fileprivate var playResolution: INPlayMediaMediaItemResolutionResult {
        switch self {
        case .signedOut: .unsupported(forReason: .loginRequired)
        case .unavailable: .unsupported(forReason: .serviceUnavailable)
        case .unsupported: .unsupported(forReason: .unsupportedMediaType)
        case .notFound: INPlayMediaMediaItemResolutionResult(mediaItemResolutionResult: .unsupported())
        }
    }

    fileprivate var affinityResolution: INUpdateMediaAffinityMediaItemResolutionResult {
        switch self {
        case .signedOut: .unsupported(forReason: .loginRequired)
        case .unavailable: .unsupported(forReason: .serviceUnavailable)
        case .unsupported: .unsupported(forReason: .unsupportedMediaType)
        case .notFound: INUpdateMediaAffinityMediaItemResolutionResult(mediaItemResolutionResult: .unsupported())
        }
    }

    fileprivate var addResolution: INAddMediaMediaItemResolutionResult {
        switch self {
        case .signedOut: .unsupported(forReason: .loginRequired)
        case .unavailable: .unsupported(forReason: .serviceUnavailable)
        case .unsupported: .unsupported(forReason: .unsupportedMediaType)
        case .notFound: INAddMediaMediaItemResolutionResult(mediaItemResolutionResult: .unsupported())
        }
    }
}
