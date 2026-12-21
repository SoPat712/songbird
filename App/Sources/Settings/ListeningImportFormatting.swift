import Foundation

/// Words for what allstarr says about a listening history import, which it sends as numbers and format names.
enum ListeningImportFormatting {
    /// How far an import has got. The server numbers its states in this order; one this build doesn't know shows
    /// nothing rather than a number.
    static func status(_ state: String?) -> String? {
        switch state?.lowercased() {
        case "0", "previewed": String(localized: "Not started")
        case "1", "pending": String(localized: "Waiting")
        case "2", "running": String(localized: "Importing")
        case "3", "completed": String(localized: "Done")
        case "4", "cancelled": String(localized: "Cancelled")
        case "5", "failed": String(localized: "Failed")
        case "6", "expired": String(localized: "Expired")
        default: nil
        }
    }

    /// The service a file came from. The server names the file's format, such as "lastfm-recent-tracks".
    static func source(_ format: String?) -> String? {
        guard let format = format?.lowercased() else { return nil }
        let services = [
            ("spotify", "Spotify"), ("apple-music", "Apple Music"), ("youtube-music", "YouTube Music"),
            ("lastfm", "Last.fm"), ("listenbrainz", "ListenBrainz"), ("maloja", "Maloja"), ("koito", "Koito"),
        ]
        return services.first { format.hasPrefix($0.0) }?.1
    }
}
