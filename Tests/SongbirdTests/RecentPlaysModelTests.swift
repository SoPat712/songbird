import Foundation
import ServerKit
import SongbirdModels
import Testing

@MainActor
@Suite(.patientLimit)
struct RecentPlaysModelTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }()
    private let locale = Locale(identifier: "en_US")
    /// Friday, November 6, 2026, 3:00 PM in New York.
    private let now = Date(timeIntervalSince1970: 1_793_995_200)

    private func play(_ id: String, hoursAgo: Double) -> RecentPlay {
        RecentPlay(
            song: LibraryTrack(track: PlayableTrack(id: id, title: id, artist: "Artist", duration: 180)),
            playedAt: now.addingTimeInterval(-hoursAgo * 3_600))
    }

    private func ids(_ model: RecentPlaysModel) -> [[String]]? {
        model.plays.map { RecentPlaysModel.days($0, calendar: calendar).map { $0.plays.map(\.play.id) } }
    }

    @Test func playsStandUnderTheListenersOwnDay() {
        // 20 hours before 3 PM is 7 PM the day before; the same moment is already today in UTC.
        let days = RecentPlaysModel.days(
            [play("a", hoursAgo: 0), play("b", hoursAgo: 14), play("c", hoursAgo: 20), play("d", hoursAgo: 80)],
            calendar: calendar)

        #expect(days.map { $0.plays.map(\.play.id) } == [["a", "b"], ["c"], ["d"]])
        let titles = days.map {
            RecentPlaysFormatting.title(
                $0.date, now: now, locale: locale, calendar: calendar)
        }
        #expect(titles == ["Today", "Yesterday", "Tuesday, November 3"])
    }

    @Test func aDayInAnotherYearSaysItsYear() {
        let title = RecentPlaysFormatting.title(
            now.addingTimeInterval(-400 * 86_400), now: now, locale: locale, calendar: calendar)
        #expect(title == "Thursday, October 2, 2025")
    }

    /// The page stayed open on the way from New York to Los Angeles, where the day began three hours later.
    @Test func anotherTimeZoneMovesThePlaysToItsOwnDays() async throws {
        let model = RecentPlaysModel()
        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 0), play("b", hoursAgo: 14), play("c", hoursAgo: 20)], next: nil)
        }
        #expect(ids(model) == [["a", "b"], ["c"]])

        var west = calendar
        west.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let days = RecentPlaysModel.days(try #require(model.plays), calendar: west)
        #expect(days.map { $0.plays.map(\.play.id) } == [["a"], ["b", "c"]])
        let titles = days.map { RecentPlaysFormatting.title($0.date, now: now, locale: locale, calendar: west) }
        #expect(titles == ["Today", "Yesterday"])
        #expect(RecentPlaysFormatting.time(now, locale: locale, calendar: west).hasPrefix("12:00"))
    }

    @Test func aSongPlayedAgainLaterIsListedTwiceAndTheSamePlayOnce() async {
        let model = RecentPlaysModel()
        await model.load { [self] _ in
            let again = play("a", hoursAgo: 3)
            return .init(plays: [play("a", hoursAgo: 1), play("b", hoursAgo: 2), again, again], next: nil)
        }
        #expect(ids(model) == [["a", "b", "a"]])
    }

    @Test func aSongPlayedOverAndOverIsOneRowThatSaysHowOften() throws {
        // The last of them was the evening before.
        let days = RecentPlaysModel.days(
            [play("a", hoursAgo: 0), play("a", hoursAgo: 1), play("a", hoursAgo: 2), play("b", hoursAgo: 3)]
                + [play("a", hoursAgo: 20)], calendar: calendar)
        #expect(days.map { $0.plays.map(\.count) } == [[3, 1], [1]])
        let entry = try #require(days.first?.plays.first)
        #expect(entry.play.playedAt == now)
        #expect(RecentPlaysFormatting.time(entry, locale: locale, calendar: calendar).hasSuffix("· 3 times"))
        let once = try #require(days.last?.plays.first)
        #expect(!RecentPlaysFormatting.time(once, locale: locale, calendar: calendar).contains("·"))
    }

    @Test func aPlayOutOfOrderGoesToItsOwnDay() {
        let days = RecentPlaysModel.days(
            [play("a", hoursAgo: 1), play("old", hoursAgo: 80), play("b", hoursAgo: 2), play("c", hoursAgo: 20)],
            calendar: calendar)
        #expect(days.map { $0.plays.map(\.play.id) } == [["a", "b"], ["c"], ["old"]])
    }

    @Test func olderPlaysAreReadUntilTheEnd() async {
        let model = RecentPlaysModel()
        let read: RecentPlaysModel.Reader = { [self] cursor in
            // A page can begin with the play the last one ended with.
            cursor == .history("one")
                ? .init(plays: [play("b", hoursAgo: 20), play("c", hoursAgo: 21)], next: nil)
                : .init(plays: [play("a", hoursAgo: 1), play("b", hoursAgo: 20)], next: .history("one"))
        }

        await model.load(read)
        #expect(ids(model) == [["a"], ["b"]] && model.next == .history("one"))
        await model.loadMore(read)
        #expect(ids(model) == [["a"], ["b", "c"]] && model.next == nil)
        await model.loadMore { _ in
            Issue.record("Nothing is left to read")
            return .init(plays: [], next: nil)
        }
    }

    /// A list that has been read far down keeps its place when a new play comes on top.
    @Test func aRefreshKeepsTheOlderPagesItReaches() async {
        let model = RecentPlaysModel()
        let first = [play("a", hoursAgo: 1), play("b", hoursAgo: 2)]
        await model.load { _ in .init(plays: first, next: .history("one")) }
        await model.loadMore { [self] _ in
            .init(plays: [play("c", hoursAgo: 3)], next: .history("two"))
        }
        await model.load { [self] _ in
            .init(plays: [play("new", hoursAgo: 0), play("a", hoursAgo: 1)], next: .history("newer"))
        }
        #expect(ids(model) == [["new", "a", "b", "c"]] && model.next == .history("two"))
    }

    /// Everything had been read; a new play on top doesn't make the end of the list unknown again.
    @Test func aRefreshAfterTheLastPageKeepsTheWholeList() async {
        let model = RecentPlaysModel()
        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 1), play("b", hoursAgo: 2)], next: .history("one"))
        }
        await model.loadMore { [self] _ in .init(plays: [play("c", hoursAgo: 3)], next: nil) }
        await model.load { [self] _ in
            .init(plays: [play("new", hoursAgo: 0), play("a", hoursAgo: 1)], next: .history("newer"))
        }
        #expect(ids(model) == [["new", "a", "b", "c"]] && model.next == nil)
    }

    /// Without a history a song played again moves to the top; its earlier play is no longer known.
    @Test func aSongPlayedAgainMovesUpWhereEachSongIsListedOnce() async {
        let model = RecentPlaysModel()
        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 1), play("b", hoursAgo: 2)], next: .songs(2))
        }
        await model.loadMore { [self] _ in
            .init(plays: [play("c", hoursAgo: 3), play("d", hoursAgo: 4)], next: .songs(4))
        }
        await model.load { [self] _ in
            .init(plays: [play("c", hoursAgo: 0), play("a", hoursAgo: 1)], next: .songs(2))
        }
        #expect(ids(model) == [["c", "a", "b", "d"]] && model.next == .songs(4))
    }

    /// The end of the list waits for an answer; a refresh that comes in between must let it ask again.
    @Test func aRefreshWhileOlderPlaysLoadLetsTheEndAskAgain() async {
        let model = RecentPlaysModel()
        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 1)], next: .history("one"))
        }
        let before = model.answers
        await model.loadMore { [self] _ in
            await model.load { [self] _ in
                .init(plays: [play("a", hoursAgo: 1)], next: .history("one"))
            }
            return .init(plays: [play("late", hoursAgo: 9)], next: nil)
        }
        #expect(ids(model) == [["a"]] && !model.isLoadingMore && model.next == .history("one"))
        #expect(model.answers == before + 1)
    }

    /// The other order: older plays asked for while a refresh was loading, and the refresh answered first. Its answer
    /// makes the page stop that request and ask again, which has to be heard while the stopped one is still ending.
    @Test func aRefreshThatAnswersFirstLetsTheEndAskAgain() async {
        let model = RecentPlaysModel()
        let refresh = HeldReader()
        let older = HeldReader()
        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 1)], next: .history("one"))
        }
        let refreshing = Task { await model.load(refresh.read) }
        await refresh.isAsked()
        let stopped = Task { await model.loadMore(older.read) }
        await older.isAsked()

        let before = model.answers
        refresh.answer(.init(plays: [play("new", hoursAgo: 0)], next: .history("newer")))
        await refreshing.value
        #expect(model.answers == before + 1)
        stopped.cancel()
        await model.loadMore { [self] cursor in
            #expect(cursor == .history("newer"))
            return .init(plays: [play("a", hoursAgo: 1)], next: nil)
        }
        #expect(ids(model) == [["new", "a"]] && !model.isLoadingMore && model.next == nil)

        // What the stopped request brings belongs to the list as it was.
        older.answer(.init(plays: [play("late", hoursAgo: 9)], next: .history("two")))
        await stopped.value
        #expect(ids(model) == [["new", "a"]] && model.next == nil)
    }

    /// A refresh that brings nothing leaves the older plays being loaded alone.
    @Test func aRefreshThatFailsLetsOlderPlaysArrive() async {
        let model = RecentPlaysModel()
        let older = HeldReader()
        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 1)], next: .history("one"))
        }
        let loading = Task { await model.loadMore(older.read) }
        await older.isAsked()
        await model.load { _ in throw URLError(.timedOut) }
        older.answer(.init(plays: [play("b", hoursAgo: 2)], next: nil))
        await loading.value
        #expect(ids(model) == [["a", "b"]] && model.next == nil)
    }

    /// The end of the list left the screen, which stops its request, and was back before that had ended.
    @Test func aStoppedRequestLetsTheEndAskAgain() async {
        let model = RecentPlaysModel()
        let older = HeldReader()
        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 1)], next: .history("one"))
        }
        let stopped = Task { await model.loadMore(older.read) }
        await older.isAsked()
        let before = model.answers
        stopped.cancel()
        older.fail(CancellationError())
        await stopped.value
        #expect(model.answers == before + 1 && !model.moreFailed && !model.isLoadingMore)
    }

    @Test func aRefreshThatDoesNotReachThemStartsOver() async {
        let model = RecentPlaysModel()
        await model.load { [self] _ in
            .init(plays: [play("old", hoursAgo: 9)], next: .history("one"))
        }
        await model.load { [self] _ in
            .init(plays: [play("new", hoursAgo: 0)], next: .history("newer"))
        }
        #expect(ids(model) == [["new"]] && model.next == .history("newer"))
    }

    /// The page can open before the server is known to keep a history. The songs listed until then have other times
    /// for the same plays, also when all of them had been read and no mark was left.
    @Test(arguments: [.songs(2), nil] as [RecentPlaysCursor?])
    func aHistoryReplacesTheSongsListedBeforeIt(next: RecentPlaysCursor?) async {
        let model = RecentPlaysModel()
        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 1), play("b", hoursAgo: 3)], next: next, kind: .songs)
        }
        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 0.9), play("a", hoursAgo: 2)], next: .history("one"), kind: .history)
        }
        #expect(ids(model) == [["a"]] && model.plays?.count == 2 && model.next == .history("one"))
    }

    /// Older plays asked for just as the history became known: its answer is the history's first page.
    @Test func olderPlaysOfTheOtherKindStartTheListOver() async {
        let model = RecentPlaysModel()
        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 1), play("b", hoursAgo: 3)], next: .songs(2), kind: .songs)
        }
        let before = model.answers
        await model.loadMore { [self] _ in
            .init(plays: [play("a", hoursAgo: 0.9), play("a", hoursAgo: 2)], next: .history("one"), kind: .history)
        }
        #expect(ids(model) == [["a"]] && model.plays?.count == 2 && model.next == .history("one"))
        #expect(model.answers == before + 1 && !model.isLoadingMore)
    }

    @Test func aFailureIsSaidOnlyWhenNothingShows() async {
        let model = RecentPlaysModel()
        await model.load { _ in throw URLError(.timedOut) }
        #expect(model.hasError && model.plays == nil)

        await model.load { [self] _ in
            .init(plays: [play("a", hoursAgo: 1)], next: .history("one"))
        }
        #expect(!model.hasError)
        await model.load { _ in throw URLError(.timedOut) }
        #expect(!model.hasError && ids(model) == [["a"]])

        await model.loadMore { _ in throw URLError(.timedOut) }
        #expect(model.moreFailed && !model.isLoadingMore && model.next == .history("one"))
        await model.loadMore { [self] _ in .init(plays: [play("b", hoursAgo: 2)], next: nil) }
        #expect(!model.moreFailed && ids(model) == [["a", "b"]])
    }

    @Test func keptPlaysShowUntilTheServerAnswers() async {
        let model = RecentPlaysModel()
        model.show(kept: [play("kept", hoursAgo: 5)])
        #expect(ids(model) == [["kept"]])
        await model.load { [self] _ in .init(plays: [play("a", hoursAgo: 1)], next: nil) }
        #expect(ids(model) == [["a"]])
        // What was kept never replaces the server's answer.
        model.show(kept: [play("kept", hoursAgo: 5)])
        #expect(ids(model) == [["a"]])
    }
}

extension RecentPlaysPage {
    /// A page of the list its mark belongs to; one without a mark is a history's last.
    fileprivate init(plays: [RecentPlay], next: RecentPlaysCursor?) {
        if case .songs? = next {
            self.init(plays: plays, next: next, kind: .songs)
        } else {
            self.init(plays: plays, next: next, kind: .history)
        }
    }
}

/// A server that answers when the test says so.
@MainActor
private final class HeldReader {
    private var waiting: CheckedContinuation<RecentPlaysPage, any Error>?

    func read(_ cursor: RecentPlaysCursor?) async throws -> RecentPlaysPage {
        try await withCheckedThrowingContinuation { waiting = $0 }
    }

    func isAsked() async {
        while waiting == nil { await Task.yield() }
    }

    func answer(_ page: RecentPlaysPage) {
        waiting?.resume(returning: page)
        waiting = nil
    }

    func fail(_ error: any Error) {
        waiting?.resume(throwing: error)
        waiting = nil
    }
}
