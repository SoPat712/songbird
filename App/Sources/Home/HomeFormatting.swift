import Foundation
import SongbirdModels

enum HomeFormatting {
    static func relativeTime(
        _ date: Date,
        now: Date,
        compact: Bool = false,
        locale: Locale = .current,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = calendar
        calendar.timeZone = timeZone
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 { return String(localized: "now", comment: "Relative time since listening to an item.") }
        if calendar.isDate(date, inSameDayAs: now) {
            if elapsed < 3_600 {
                let minutes = Int(elapsed / 60).formatted(.number.locale(locale))
                return compact
                    ? String(
                        localized: "\(minutes)m ago", locale: locale,
                        comment: "Relative time since listening to an item.")
                    : String(
                        localized: "\(minutes) min ago", locale: locale,
                        comment: "Relative time since listening to an item.")
            }
            let hours = Int(elapsed / 3_600).formatted(.number.locale(locale))
            return compact
                ? String(
                    localized: "\(hours)h ago", locale: locale, comment: "Relative time since listening to an item.")
                : String(
                    localized: "\(hours) hr ago", locale: locale, comment: "Relative time since listening to an item.")
        }
        let days =
            calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
            ).day ?? 0
        if days == 1 { return String(localized: "Yesterday", comment: "Relative time since listening to an item.") }
        if (2..<7).contains(days) {
            return CachedFormatting.string(
                from: date, template: "EEEE", locale: locale, calendar: calendar, timeZone: timeZone)
        }
        return CachedFormatting.string(
            from: date, dateStyle: .short, locale: locale, calendar: calendar, timeZone: timeZone)
    }

    static func mixMetadata(_ mix: Mix, locale: Locale = .current) -> String {
        "\(songCount(mix.tracks.count, locale: locale)) · \(duration(mix.duration, locale: locale))"
    }

    static func showsStoredMix(_ mix: AllstarrMix) -> Bool {
        MixPresentation.showsOnHome(mix)
    }

    static func mixReason(_ reason: String, title: String) -> String? {
        MixPresentation.reason(reason, title: title)
    }

    static func releaseMetadata(_ releases: [AllstarrRelease], locale: Locale = .current) -> String {
        var artists: [String] = []
        for release in releases where !artists.contains(release.artist.name) {
            artists.append(release.artist.name)
        }
        let names = artists.prefix(2).map { MediaTitleFormatting.artist($0) }.joined(separator: ", ")
        let remaining = max(0, artists.count - 2)
        let title = String(
            AttributedString(localized: "^[\(releases.count) new release](inflect: true)", locale: locale).characters)
        guard !names.isEmpty else { return title }
        if remaining > 0 {
            return String(
                localized: "\(title) · \(names) and \(remaining.formatted(.number.locale(locale))) more", locale: locale
            )
        }
        return String(localized: "\(title) · \(names)", locale: locale)
    }

    static func songCount(_ count: Int, locale: Locale = .current) -> String {
        CachedFormatting.count(count, noun: "song", locale: locale) {
            String(AttributedString(localized: "^[\($0) song](inflect: true)", locale: locale).characters)
        }
    }

    static func duration(_ duration: TimeInterval, locale: Locale = .current) -> String {
        guard duration.isFinite, duration >= 0, duration < Double(Int.max) else {
            return String(localized: "0 min", locale: locale, comment: "Listening duration in hours and minutes.")
        }
        let minutes = Int((duration / 60).rounded())
        let hours = minutes / 60
        let remainder = (minutes % 60).formatted(.number.locale(locale))
        if hours == 0 {
            return String(
                localized: "\(remainder) min", locale: locale, comment: "Listening duration in hours and minutes.")
        }
        return String(
            localized: "\(hours.formatted(.number.locale(locale))) hr \(remainder) min", locale: locale,
            comment: "Listening duration in hours and minutes.")
    }
}
