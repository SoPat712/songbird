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

    /// The service a file came from, read from the file format the server names, such as "example-listening-history".
    static func source(_ format: String?) -> String? {
        guard let service = format?.split(separator: "-").first else { return nil }
        return ForYouFormatting.serviceName(String(service))
    }
}
