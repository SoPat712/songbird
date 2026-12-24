import Foundation
import Observation
import ServerKit
import SongbirdModels

/// A day's plays on Recently played's own page.
struct RecentPlaysDay: Identifiable, Equatable {
    /// The day's first moment.
    let date: Date
    var plays: [RecentPlaysEntry]
    var id: Date { date }
}

/// One play. A song played twice is two of them.
struct RecentPlaysEntry: Identifiable, Equatable {
    struct ID: Hashable {
        let song: String
        let playedAt: Date
    }

    let play: RecentPlay
    var id: ID { ID(song: play.song.id, playedAt: play.playedAt) }
}

/// Everything the listener has played, newest first, read a page at a time.
@MainActor
@Observable
final class RecentPlaysModel {
    typealias Reader = @MainActor (RecentPlaysCursor?) async throws -> RecentPlaysPage

    /// Nil until something is known.
    private(set) var days: [RecentPlaysDay]?
    private(set) var hasError = false
    private(set) var moreFailed = false
    private(set) var next: RecentPlaysCursor?
    /// Rises whenever the end of the list has to ask for more again: with every answer, and when its request was
    /// stopped.
    private(set) var answers = 0
    /// Which list the plays are from; nil until the server has answered.
    @ObservationIgnored private var kind: RecentPlaysPage.Kind?
    @ObservationIgnored private var plays: [RecentPlay] = []
    @ObservationIgnored private var loadID = UUID()
    /// The request for older plays whose answer is still wanted.
    @ObservationIgnored private var moreID: UUID?

    var isLoadingMore: Bool { moreID != nil }
    var songIDs: [String] { plays.map(\.id) }
    /// The first page's plays, to show at once the next time.
    @ObservationIgnored private(set) var firstPage: [RecentPlay] = []

    /// Shows kept plays until the server's arrive.
    func show(kept: [RecentPlay], calendar: Calendar) {
        guard days == nil else { return }
        set(kept, calendar: calendar)
    }

    /// Reads the newest plays again. Pages read before stay when the new ones reach back to them, so a list that
    /// catches up behind the listener keeps its place.
    func load(calendar: Calendar, _ read: Reader) async {
        let request = UUID()
        loadID = request
        hasError = false
        do {
            let page = try await read(nil)
            guard loadID == request, !Task.isCancelled else { return }
            start(with: page, calendar: calendar)
        } catch {
            guard loadID == request, !Task.isCancelled else { return }
            hasError = days == nil
        }
    }

    /// Puts a first page on top of what was read before, or in its place.
    private func start(with page: RecentPlaysPage, calendar: Calendar) {
        // Older plays asked for until now would follow the list as it was. Only an answer ends that request: a
        // refresh that fails or is stopped leaves it to arrive.
        moreID = nil
        moreFailed = false
        answers += 1
        firstPage = page.plays
        let older = olderPlays(than: page)
        kind = page.kind
        guard !older.isEmpty else {
            next = page.next
            return set(page.plays, calendar: calendar)
        }
        set(page.plays + older, calendar: calendar)
        // A list that is counted rather than marked has moved by the songs that came on top.
        if case .songs? = next { next = .songs(plays.count) }
    }

    /// What was read before and lies past a new first page; empty when the page doesn't reach it, or is from the
    /// other kind of list.
    private func olderPlays(than page: RecentPlaysPage) -> [RecentPlay] {
        guard page.kind == kind, let oldest = page.plays.last?.playedAt, page.next != nil,
            plays.contains(where: { $0.playedAt >= oldest })
        else { return [] }
        let older = plays.filter { $0.playedAt < oldest }
        // Without a history each song is listed once, by its last play.
        guard page.kind == .songs else { return older }
        let songs = Set(page.plays.map(\.id))
        return older.filter { !songs.contains($0.id) }
    }

    func loadMore(calendar: Calendar, _ read: Reader) async {
        guard let cursor = next, !isLoadingMore else { return }
        let request = UUID()
        moreID = request
        moreFailed = false
        do {
            let page = try await read(cursor)
            guard moreID == request else { return }
            // The server turned out to keep a history, or no longer does: this is that list's first page.
            guard page.kind == kind else { return start(with: page, calendar: calendar) }
            moreID = nil
            answers += 1
            next = page.next == cursor ? nil : page.next
            set(plays + page.plays, calendar: calendar)
        } catch {
            guard moreID == request else { return }
            moreID = nil
            // Stopped because the end left the screen. If it is back already, it was turned away while this ran.
            if Task.isCancelled { answers += 1 } else { moreFailed = true }
        }
    }

    private func set(_ new: [RecentPlay], calendar: Calendar) {
        let grouped = Self.days(new, calendar: calendar)
        plays = grouped.flatMap { $0.plays.map(\.play) }
        if days != grouped { days = grouped }
    }

    /// Plays by the day they were on, newest first, each play once: a page can start with what the last one ended with.
    static func days(_ plays: [RecentPlay], calendar: Calendar) -> [RecentPlaysDay] {
        var seen: Set<RecentPlaysEntry.ID> = []
        var days: [RecentPlaysDay] = []
        for entry in plays.map(RecentPlaysEntry.init) where seen.insert(entry.id).inserted {
            let date = calendar.startOfDay(for: entry.play.playedAt)
            if days.last?.date == date {
                days[days.count - 1].plays.append(entry)
            } else if let index = days.firstIndex(where: { $0.date <= date }) {
                // The server's order is by time; one out of place still goes to its own day.
                if days[index].date == date {
                    days[index].plays.append(entry)
                } else {
                    days.insert(RecentPlaysDay(date: date, plays: [entry]), at: index)
                }
            } else {
                days.append(RecentPlaysDay(date: date, plays: [entry]))
            }
        }
        return days
    }
}

enum RecentPlaysFormatting {
    /// "Today", "Yesterday", "Monday, December 21", with the year for another year's.
    static func title(_ day: Date, now: Date, locale: Locale, calendar: Calendar, timeZone: TimeZone) -> String {
        var calendar = calendar
        calendar.timeZone = timeZone
        if calendar.isDate(day, inSameDayAs: now) { return String(localized: "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(day, inSameDayAs: yesterday)
        {
            return String(localized: "Yesterday")
        }
        let isThisYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        return CachedFormatting.string(
            from: day, template: isThisYear ? "EEEEMMMMd" : "EEEEMMMMdyyyy", locale: locale, calendar: calendar,
            timeZone: timeZone)
    }

    /// "12:41 PM", or as the listener's region writes it.
    static func time(_ date: Date, locale: Locale, calendar: Calendar, timeZone: TimeZone) -> String {
        CachedFormatting.string(from: date, template: "jmm", locale: locale, calendar: calendar, timeZone: timeZone)
    }
}
