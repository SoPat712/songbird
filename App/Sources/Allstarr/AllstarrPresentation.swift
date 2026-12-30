import Foundation
import ServerKit
import SongbirdModels

enum AllstarrPresentation {
    static func duration(_ duration: TimeInterval) -> String {
        guard duration.isFinite, duration >= 0, duration < Double(Int.max) else { return "—" }
        let seconds = Int(duration)
        return Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
    }

    static func supports(
        _ feature: AllstarrCapabilities.Feature,
        isAllstarr: Bool,
        capabilities: AllstarrCapabilities?
    ) -> Bool {
        isAllstarr && capabilities?.supports(feature) == true
    }

    static func supportsLyricsVersions(isAllstarr: Bool, capabilities: AllstarrCapabilities?) -> Bool {
        supports(.lyricsSources, isAllstarr: isAllstarr, capabilities: capabilities)
            && capabilities?.supports(.lyricsVersions) == true
    }

    static func canRematch(itemId: String, facts: ItemFacts?, playback: PlaybackFacts?) -> Bool {
        ItemFactsSource(facts: facts, playback: playback, isAllstarr: true).canRematch
    }

    static func reportKindTitle(_ kind: AllstarrReportKind) -> String {
        switch kind {
        case .wrongSong: String(localized: "Wrong song", comment: "Reason for reporting a problem with a song.")
        case .wrongLyrics: String(localized: "Wrong lyrics", comment: "Reason for reporting a problem with a song.")
        case .wontPlay: String(localized: "Won't play", comment: "Reason for reporting a problem with a song.")
        case .badQuality: String(localized: "Bad quality", comment: "Reason for reporting a problem with a song.")
        case .wrongInfo: String(localized: "Wrong info", comment: "Reason for reporting a problem with a song.")
        case .other: String(localized: "Something else", comment: "Reason for reporting a problem with a song.")
        }
    }

    static func reportNote(details: String, kind: AllstarrReportKind) -> String? {
        let trimmed = details.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2_000 else { return nil }
        // The endpoint requires a note even when the listener omits optional details.
        return trimmed.isEmpty ? reportKindTitle(kind) : trimmed
    }

    static func lyricsProviderName(_ sourceId: String) -> String {
        let providerId = String(sourceId.split(separator: ":", maxSplits: 1).first ?? Substring(sourceId))
        return switch providerId.lowercased() {
        case "lrclib": "LRCLIB"
        case "lrcmux": "LRCMux"
        case "lrc.red", "lrcred": "lrc.red"
        case "server", "backend": String(localized: "Your server", comment: "Lyrics source.")
        case "library": String(localized: "Library", comment: "Lyrics source.")
        case "genius": "Genius"
        default: providerId
        }
    }
}

struct LyricsVersionPager: Equatable, Sendable {
    let providers: [String]

    var count: Int { providers.count }

    func title(at index: Int) -> String? {
        guard providers.indices.contains(index) else { return nil }
        let provider = providers[index]
        let total = providers.filter { $0 == provider }.count
        guard total > 1 else { return provider }
        let ordinal = providers.prefix(index + 1).filter { $0 == provider }.count
        return String(
            localized:
                "\(provider) · \(ordinal.formatted(.number.grouping(.never))) of \(total.formatted(.number.grouping(.never)))",
            comment: "Lyrics version from a provider, with its position among that provider's versions.")
    }

    func pageLabel(at index: Int) -> String? {
        guard providers.indices.contains(index) else { return nil }
        return String(
            localized:
                "Version \((index + 1).formatted(.number.grouping(.never))) of \(count.formatted(.number.grouping(.never)))"
        )
    }

    func buttonTitle(at index: Int, isInUse: Bool) -> String? {
        guard providers.indices.contains(index) else { return nil }
        return isInUse
            ? String(
                localized: "Keep \(providers[index])", comment: "Button to keep the currently selected lyrics provider."
            ) : String(localized: "Use This Version")
    }
}
