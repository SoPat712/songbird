import Foundation
import ServerKit
import SongbirdModels

/// What to tell a listener whose chosen service didn't play the song.
enum SourcePickNotice {
    /// Nil when the chosen service plays it, or when the server doesn't say which one does.
    static func text(wanted: AllstarrProvider, attempts: AllstarrPlaybackAttempts) -> String? {
        let service = PlayFromChoices.service(wanted.id)
        let attempt = attempts.attempts.last { PlayFromChoices.service($0.providerId) == service }
        if attempts.failed { return reason(wanted.name, attempt?.outcome) }
        guard let provider = attempts.provider, PlayFromChoices.service(provider.id) != service else { return nil }
        let playing = String(
            localized: "Playing from \(provider.name).", comment: "After why the chosen service didn't play the song.")
        return "\(reason(wanted.name, attempt?.outcome)) \(playing)"
    }

    /// For a song that plays on from its old source, as the chosen one brought no sound. The server may believe that it
    /// did: a file nobody could play, or one that came too slowly.
    static func text(
        wanted: AllstarrProvider, givenUpAfter attempts: AllstarrPlaybackAttempts?, playing: AllstarrProvider?
    ) -> String {
        let service = PlayFromChoices.service(wanted.id)
        let hasDelivered = attempts?.provider.map { PlayFromChoices.service($0.id) == service } ?? false
        let attempt = attempts?.attempts.last { PlayFromChoices.service($0.providerId) == service }
        let why =
            !hasDelivered && attempt != nil
            ? reason(wanted.name, attempt?.outcome) : String(localized: "Couldn't play from \(wanted.name).")
        guard let playing, PlayFromChoices.service(playing.id) != service else { return why }
        let still = String(
            localized: "Still playing from \(playing.name).",
            comment: "After why the chosen service didn't play the song.")
        return "\(why) \(still)"
    }

    private static func reason(_ name: String, _ outcome: AllstarrPlaybackAttempts.Attempt.Outcome?) -> String {
        switch outcome {
        case .rateLimited, .paused: String(localized: "\(name) is busy.")
        case .timedOut: String(localized: "\(name) took too long.")
        case .notFound: String(localized: "\(name) doesn't have this song.")
        case .unplayable: String(localized: "\(name)'s file won't play.")
        case .blocked, .unavailable, nil: String(localized: "\(name) isn't available.")
        }
    }
}
