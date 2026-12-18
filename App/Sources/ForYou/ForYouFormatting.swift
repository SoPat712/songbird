import Foundation
import SongbirdModels

struct ForYouStoredMix: Identifiable, Hashable, Sendable {
    let summary: AllstarrMix
    let coverURL: URL?

    var id: String { summary.id }
    var isReady: Bool { summary.state == .ready }
    var isFromYourServices: Bool { summary.section == "yourServices" }

    var isDaily: Bool {
        ForYouFormatting.key(summary.kind).hasPrefix("daily")
            || summary.name.localizedLowercase.hasPrefix("daily mix")
    }

    var subtitle: String {
        switch summary.state {
        case .building: return String(localized: "Building your mix…")
        case .needsListening: return String(localized: "Listen more to unlock")
        case .empty: return String(localized: "No songs yet")
        case .ready: return ForYouFormatting.refreshDay(kind: summary.kind) ?? summary.description
        }
    }

    /// The one short line under a Made for you tile's title.
    var tileSubtitle: String { ForYouFormatting.tileSubtitle(summary) }

    var serviceProvider: AllstarrProvider? { ForYouFormatting.serviceProvider(summary.source) }
    var serviceName: String { serviceProvider?.name ?? String(localized: "Your service") }

    var serviceLine: String {
        summary.inApps ? String(localized: "\(serviceName) · In your apps") : serviceName
    }

    var serviceAccessibilityLabel: String {
        summary.inApps
            ? String(localized: "\(summary.name), from \(serviceName), in your apps")
            : String(localized: "\(summary.name), from \(serviceName)")
    }
}

enum ForYouFormatting {
    static func key(_ value: String) -> String {
        value.lowercased().filter(\.isLetter)
    }

    /// Service feeds take precedence over daily names, keeping one card in the server's section.
    static func splitMixes(
        _ mixes: [ForYouStoredMix]
    ) -> (
        daily: [ForYouStoredMix], madeForYou: [ForYouStoredMix], yourServices: [ForYouStoredMix]
    ) {
        var daily: [ForYouStoredMix] = []
        var personal: [ForYouStoredMix] = []
        var services: [ForYouStoredMix] = []
        for mix in mixes {
            if mix.isFromYourServices {
                services.append(mix)
            } else if mix.isDaily {
                daily.append(mix)
            } else {
                personal.append(mix)
            }
        }
        return (daily, personal, services)
    }

    /// A service's name as people write it, from its id, for the places the server sent only an id: a feed's
    /// source, or an older item id such as `ext-deezer-album-…` (an album page opened from the player said "deezer").
    /// The gateway and the variant in an id don't name the service: "spotiflac-tidal-web" is Tidal.
    /// An id that isn't known is at least capitalized, so it reads as a name.
    static func serviceName(_ source: String) -> String {
        let names = [
            "spotify": "Spotify", "apple": "Apple Music", "applemusic": "Apple Music", "lastfm": "Last.fm",
            "listenbrainz": "ListenBrainz", "deezer": "Deezer", "tidal": "Tidal", "qobuz": "Qobuz",
            "soundcloud": "SoundCloud", "youtube": "YouTube", "youtubemusic": "YouTube Music",
            "amazon": "Amazon Music", "amazonmusic": "Amazon Music", "bandcamp": "Bandcamp",
            "netease": "NetEase", "neteaselyrics": "NetEase", "qqmusic": "QQ Music", "lrcmux": "LRCMux",
            "jiosaavn": "JioSaavn", "ytmusic": "YouTube Music",
        ]
        if let name = names[key(source)] { return name }
        let parts = source.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if let name = parts.lazy.compactMap({ names[$0] }).first { return name }
        let gateways: Set = ["spotiflac", "squidwtf", "web", "download", "ext"]
        let word = parts.first { !gateways.contains($0) } ?? parts.first ?? source
        return word.prefix(1).uppercased() + word.dropFirst()
    }

    /// SongProviderIcon fetches glyph bytes by provider id; the relative route identifies its cached variant.
    static func serviceProvider(_ source: String?) -> AllstarrProvider? {
        guard let source, !source.isEmpty else { return nil }
        let name = serviceName(source)
        let route = URL(string: "allstarr/v1/providers")?
            .appendingPathComponent(source)
            .appendingPathComponent("icon")
            .appending(queryItems: [
                URLQueryItem(name: "variant", value: "glyph"), URLQueryItem(name: "format", value: "png"),
            ])
        return AllstarrProvider(id: source, name: name, iconURL: nil, glyphURL: route)
    }

    static func kind(_ release: AllstarrRelease) -> String {
        switch key(release.kind) {
        case "album": return String(localized: "Album", comment: "Music release type.")
        case "single": return String(localized: "Single", comment: "Music release type.")
        case "ep": return String(localized: "EP", comment: "Music release type.")
        default: return release.kind.capitalized
        }
    }

    static func date(_ release: AllstarrRelease, locale: Locale, timeZone: TimeZone) -> String? {
        guard let raw = release.date, !raw.isEmpty else { return nil }
        guard let date = parsedDate(raw, timeZone: timeZone) else { return raw }
        return CachedFormatting.string(from: date, template: "MMM d", locale: locale, timeZone: timeZone)
    }

    /// Newest first by release date, undated last, otherwise in the server's order. The page's saved list and its
    /// fresh one arrive in different orders; sorting both the same way keeps rows from trading places on opening.
    static func newestFirst(_ releases: [AllstarrRelease], timeZone: TimeZone) -> [AllstarrRelease] {
        let dated = releases.enumerated().map {
            (offset: $0.offset, release: $0.element, date: parsedDate($0.element.date, timeZone: timeZone))
        }
        return dated.sorted { first, second in
            switch (first.date, second.date) {
            case (let a?, let b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return first.offset < second.offset
            }
        }.map(\.release)
    }

    static func parsedDate(_ raw: String?, timeZone: TimeZone) -> Date? {
        guard let raw else { return nil }
        let parts = raw.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 0, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard let date = calendar.date(from: components) else { return nil }
        let resolved = calendar.dateComponents([.year, .month, .day], from: date)
        guard resolved.year == components.year, resolved.month == components.month,
            resolved.day == components.day
        else { return nil }
        return date
    }

    /// The day a stored mix refreshes, for the kinds whose schedule is fixed.
    static func refreshDay(kind: String) -> String? {
        switch key(kind) {
        case "discoverweekly": String(localized: "Monday", comment: "Refresh day for the weekly discovery mix.")
        case "releaseradar": String(localized: "Friday", comment: "Refresh day for the release radar mix.")
        case "onrepeat": String(localized: "Today", comment: "Refresh day for the on-repeat mix.")
        default: nil
        }
    }

    /// A Made for you tile's one short line: the refresh day, the source, or a short date.
    /// Server descriptions vary, so anything else stays as written for the tile to truncate.
    static func tileSubtitle(_ mix: AllstarrMix, locale: Locale = .current) -> String {
        switch mix.state {
        case .building:
            return String(localized: "Building…", comment: "Short subtitle for a mix that is still being made.")
        case .needsListening:
            return String(
                localized: "Listen more", comment: "Short subtitle for a mix that unlocks with more listening.")
        case .empty: return String(localized: "No songs yet")
        case .ready: break
        }
        if let day = refreshDay(kind: mix.kind) { return day }
        let description = mix.description.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard let reason = MixPresentation.reason(description, title: mix.name) else {
            return mix.itemCount > 0
                ? CachedFormatting.count(mix.itemCount, noun: "song") {
                    String(AttributedString(localized: "^[\($0) song](inflect: true)").characters)
                } : ""
        }
        return updatedDay(in: reason, locale: locale) ?? source(in: reason) ?? since(in: reason, locale: locale)
            ?? reason
    }

    /// Made for you pages, `size` mixes each: ready mixes first, locked ones last, each keeping the server's order.
    static func pages<Mix>(_ mixes: [Mix], size: Int, isReady: (Mix) -> Bool) -> [[Mix]] {
        guard size > 0 else { return [] }
        let ordered = mixes.filter(isReady) + mixes.filter { !isReady($0) }
        return stride(from: 0, to: ordered.count, by: size).map { Array(ordered[$0..<min($0 + size, ordered.count)]) }
    }

    /// "Music for focus, updated Monday" → "Monday", in the listener's language.
    private static func updatedDay(in text: String, locale: Locale) -> String? {
        guard var day = word(after: "updated", in: text)?.lowercased() else { return nil }
        if day.hasPrefix("every ") { day.removeFirst("every ".count) }
        if day == "today" { return String(localized: "Today", comment: "Refresh day for the on-repeat mix.") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        guard let index = calendar.weekdaySymbols.firstIndex(where: { $0.lowercased() == day }) else { return nil }
        calendar.locale = locale
        return calendar.standaloneWeekdaySymbols[index].capitalized(with: locale)
    }

    /// "From Last.fm" → "Last.fm"; longer phrases like "From your linked playlist" aren't a source name.
    private static func source(in text: String) -> String? {
        guard text.lowercased().hasPrefix("from ") else { return nil }
        let name = text.dropFirst("from ".count).trimmingCharacters(in: .whitespaces)
        guard let first = name.first, first.isUppercase, !name.contains(where: \.isWhitespace) else { return nil }
        return name
    }

    /// "Not played since October 2025" → "Since Oct 2025".
    private static func since(in text: String, locale: Locale) -> String? {
        guard let raw = word(after: "since", in: text) else { return nil }
        let posix = Locale(identifier: "en_US_POSIX")
        let gmt = TimeZone(secondsFromGMT: 0) ?? .gmt
        let formats = [("MMMM yyyy", "MMMyyyy"), ("MMM yyyy", "MMMyyyy"), ("MMMM", "LLL"), ("yyyy", "yyyy")]
        for (input, template) in formats {
            guard let date = CachedFormatting.date(from: raw, format: input, locale: posix, timeZone: gmt) else {
                continue
            }
            let short = CachedFormatting.string(from: date, template: template, locale: locale, timeZone: gmt)
            return String(
                localized: "Since \(short)",
                comment: "Short mix subtitle: when its songs were last played, such as Since Oct 2025.")
        }
        return nil
    }

    /// The rest of `text` after its last whole-word `marker`, without closing punctuation.
    private static func word(after marker: String, in text: String) -> String? {
        guard let range = text.range(of: "\(marker) ", options: [.caseInsensitive, .backwards]),
            range.lowerBound == text.startIndex || text[text.index(before: range.lowerBound)].isWhitespace
        else { return nil }
        let rest = text[range.upperBound...].trimmingCharacters(
            in: .whitespaces.union(CharacterSet(charactersIn: ".!")))
        return rest.isEmpty ? nil : rest
    }

    static func isThisWeek(
        _ release: AllstarrRelease, now: Date, calendar: Calendar, timeZone: TimeZone
    ) -> Bool {
        var calendar = calendar
        calendar.timeZone = timeZone
        guard let date = parsedDate(release.date, timeZone: timeZone),
            let firstDay = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)),
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        else {
            return false
        }
        return date >= firstDay && date < tomorrow
    }
}

extension AllstarrRelease {
    /// The release as the album its page opens.
    var album: AlbumSummary {
        AlbumSummary(
            id: albumId, title: title, artist: artist.name, year: date.flatMap { Int($0.prefix(4)) },
            artworkURL: coverURL
        )
    }
}
