import Foundation
import SongbirdModels

enum AlbumFormatting {
    static func albumCount(_ count: Int) -> String {
        CachedFormatting.count(count, noun: "album") {
            String(AttributedString(localized: "^[\($0) album](inflect: true)").characters)
        }
    }

    /// The first of the artists a release is credited to: a soundtrack's full credit ran past its cover.
    static func leadArtist(_ album: AlbumSummary) -> String {
        MediaTitleFormatting.artist(album.artist.components(separatedBy: ", ").first ?? album.artist)
    }

    /// Singles, EPs and albums together.
    static func releaseCount(_ count: Int) -> String {
        CachedFormatting.count(count, noun: "release") {
            String(AttributedString(localized: "^[\($0) release](inflect: true)").characters)
        }
    }

    static func artistAndYear(_ album: AlbumSummary) -> String {
        [MediaTitleFormatting.artist(album.artist), album.year.map { $0.formatted(.number.grouping(.never)) }]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// An album tile's caption on the album page: "2024 · 12 songs", or the year alone when the
    /// count is unknown or zero.
    static func yearAndSongs(_ album: AlbumSummary) -> String {
        [
            album.year.map { $0.formatted(.number.grouping(.never)) },
            album.songCount.flatMap { $0 > 0 ? songs($0) : nil },
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    /// What stands under an album on a shelf. With allstarr only its year: the media server counts the songs it has of
    /// an album, and the page behind the cover has the services' songs of it too, so "5 songs" opened a page of 15.
    static func shelfLine(_ album: AlbumSummary, isAllstarr: Bool) -> String {
        isAllstarr ? album.year.map { $0.formatted(.number.grouping(.never)) } ?? "" : yearAndSongs(album)
    }

    /// How much of the album a playlist holds: "3 songs from this album".
    static func songsFromAlbum(_ count: Int) -> String {
        String(AttributedString(localized: "^[\(count) song](inflect: true) from this album").characters)
    }

    static func songs(_ count: Int) -> String {
        String(AttributedString(localized: "^[\(count) song](inflect: true)").characters)
    }

    /// The line under an album's name on its page: "Indie Folk · 2026 · 41 min". What isn't known is left out.
    static func facts(genres: [String], year: Int?, duration: TimeInterval?) -> String {
        [
            genres.lazy.compactMap { MediaTitleFormatting.shownGenre($0) }.first,
            year.map { $0.formatted(.number.grouping(.never)) },
            duration.flatMap { $0 > 0 ? albumDuration($0) : nil },
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    static func metadata(songCount: Int, duration: TimeInterval?, playCount: Int?) -> String {
        var parts = [songs(songCount)]
        if let duration { parts.append(albumDuration(duration)) }
        if let playCount, playCount > 0 {
            parts.append(String(localized: "played \(playCount.formatted())×"))
        }
        return parts.joined(separator: " · ")
    }

    static func albumDuration(_ duration: TimeInterval) -> String {
        let minutes = seconds(duration, divisor: 60, rounded: true)
        guard minutes >= 60 else {
            return String(
                localized: "\(minutes.formatted(.number.grouping(.never))) min", comment: "Album duration in minutes.")
        }
        return String(
            localized:
                "\((minutes / 60).formatted(.number.grouping(.never))) hr \((minutes % 60).formatted(.number.grouping(.never))) min",
            comment: "Album duration in hours and minutes.")
    }

    static func trackDuration(_ duration: TimeInterval?) -> String {
        guard let duration, duration.isFinite, duration >= 0 else { return "–:––" }
        let total = seconds(duration)
        return Duration.seconds(total).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
    }

    static func playCount(_ count: Int) -> String {
        count > 0 ? String(localized: "Played \(count.formatted())×") : String(localized: "Not played yet")
    }

    /// A nil count is one still loading: the line leaves it out rather than show a number about to change.
    static func trackSubtitle(featuring: [String], playCount: Int?) -> String {
        let names = featuring.map { MediaTitleFormatting.artist($0) }
        guard let playCount else {
            return names.isEmpty ? "" : String(localized: "feat. \(artistNames(names))")
        }
        guard !names.isEmpty else { return self.playCount(playCount) }
        let count =
            playCount > 0 ? String(localized: "played \(playCount.formatted())×") : String(localized: "Not played yet")
        return String(localized: "feat. \(artistNames(names)) · \(count)")
    }

    /// Record labels worth showing, trimmed. MusicBrainz tags a self-released album "[no label]"; taggers copy
    /// the placeholder into the file, and pages printed it as if it were a label's name.
    static func realLabels(_ labels: [String]) -> [String] {
        labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.lowercased() != "[no label]" }
    }

    /// Release dates are days kept as midnight UTC: in the phone's own time zone they'd be the day before in America.
    static func releaseLine(date: Date?, label: String?, locale: Locale = .current) -> String? {
        var parts: [String] = []
        if let date {
            let day = CachedFormatting.string(from: date, dateStyle: .long, locale: locale, timeZone: .gmt)
            parts.append(String(localized: "Released \(day)"))
        }
        if let label = realLabels([label].compactMap { $0 }).first {
            parts.append(label)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func artistNames(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return String(
            localized: "\(names.dropLast().joined(separator: ", ")) & \(last)",
            comment: "List of featured artists, joining the final name.")
    }

    private static func seconds(_ duration: TimeInterval, divisor: Double = 1, rounded: Bool = false) -> Int {
        guard duration.isFinite, duration > 0 else { return 0 }
        let value = rounded ? (duration / divisor).rounded() : (duration / divisor).rounded(.down)
        guard value < Double(Int.max) else { return Int.max }
        return Int(value)
    }
}
