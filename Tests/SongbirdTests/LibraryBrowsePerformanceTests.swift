import Foundation
import ServerKit
import SongbirdModels
import Testing

@testable import Player

@Suite(.patientLimit)
struct LibraryBrowsePerformanceTests {
    @Test func emptyNonletterBucketUsesOnlyTwoCountRequests() async throws {
        let log = BrowseRequestLog()
        let requests = LibraryBrowseRequests(songCount: { before, after in
            await log.count(before: before, after: after)
            return 0
        })

        let offset = try await requests.nonletterSongOffset(total: 60_000)

        #expect(offset == nil)
        let counts = await log.counts
        #expect(counts.count == 2)
        #expect(counts[0].before == "A")
        #expect(counts[0].after == nil)
        #expect(counts[1].before == nil)
        #expect(counts[1].after == "[")
        #expect(await log.pages.isEmpty)
    }

    @Test(arguments: [true, false])
    func nonletterBucketFindsEitherEndOfServerOrdering(beforeA: Bool) async throws {
        let log = BrowseRequestLog()
        let requests = LibraryBrowseRequests(songCount: { before, after in
            await log.count(before: before, after: after)
            return beforeA || after != nil ? 12 : 0
        })

        let offset = try await requests.nonletterSongOffset(total: 60_000)

        #expect(offset == (beforeA ? 0 : 59_988))
        #expect(await log.counts.count == (beforeA ? 1 : 2))
    }

    @Test(arguments: [true, false])
    func unavailableNonletterCountsDoNotStartPageRequests(rejected: Bool) async throws {
        let log = BrowseRequestLog()
        let requests = LibraryBrowseRequests(songCount: { before, after in
            await log.count(before: before, after: after)
            if rejected { throw SongOffsetError.unavailable }
            return -1
        })

        await #expect(throws: SongOffsetError.unavailable) {
            _ = try await requests.nonletterSongOffset(total: 60_000)
        }

        #expect(await log.counts.count == 1)
        #expect(await log.pages.isEmpty)
    }

    @Test(arguments: DecadeAlbumSort.allCases)
    func decadePagesRequestTheSelectedSortAndKeepServerOrder(sort: DecadeAlbumSort) async throws {
        let log = BrowseRequestLog()
        let requests = LibraryBrowseRequests(albums: { decade, sort, start, limit in
            await log.page(decade: decade, sort: sort, start: start, limit: limit)
            return (
                [
                    AlbumSummary(id: "server-first", title: "Zulu", artist: "Artist", year: 1994),
                    AlbumSummary(id: "server-second", title: "Alpha", artist: "Other", year: 1998),
                ], 3_000
            )
        })

        let page = try await requests.albums(in: Decade(startYear: 1990), sort: sort, startIndex: 200, limit: 200)

        #expect(page.albums.map(\.id) == ["server-first", "server-second"])
        #expect(page.total == 3_000)
        let pages = await log.pages
        let query = try #require(pages.first)
        #expect(pages.count == 1)
        #expect(query.decade == Decade(startYear: 1990))
        #expect(query.sort == sort)
        #expect(query.start == 200)
        #expect(query.limit == 200)
    }

    @Test func decadePagerWaitsForViewportAndAdvancesByRawPageCount() async throws {
        let log = BrowseRequestLog()
        let requests = LibraryBrowseRequests(albums: { decade, sort, start, limit in
            await log.page(decade: decade, sort: sort, start: start, limit: limit)
            return (browseAlbums(start: start, count: start == 0 ? 200 : 3, repeatsFirst: start > 0), 203)
        })
        let pager = DecadeAlbumPager(requests: requests, decade: Decade(startYear: 1990), sort: .newest)

        let first = try await pager.load()
        #expect(first.albums.count == 200)
        #expect(first.nextStartIndex == 200)
        #expect(first.total == 203)
        #expect(await log.pages.count == 1)
        #expect(try await pager.loadMore(near: "album-0") == nil)
        #expect(await log.pages.count == 1)
        let next = try #require(try await pager.loadMore(near: "album-190"))
        #expect(next.albums.count == 202)
        #expect(next.nextStartIndex == 203)
        #expect(try await pager.loadMore(near: "album-202") == nil)
        let pages = await log.pages
        #expect(pages.map(\.start) == [0, 200])
    }

    /// A list scrolled further is read again as far as it had got, so its place isn't lost.
    @Test func decadePagerReadsAsFarAsTheListHadGot() async throws {
        let log = BrowseRequestLog()
        let requests = LibraryBrowseRequests(albums: { decade, sort, start, limit in
            await log.page(decade: decade, sort: sort, start: start, limit: limit)
            return (browseAlbums(start: start, count: 200), 3_000)
        })
        let pager = DecadeAlbumPager(requests: requests, decade: Decade(startYear: 1990), sort: .newest)

        #expect(try await pager.load(atLeast: 400).albums.count == 400)
        #expect(await log.pages.map(\.start) == [0, 200])
    }

    @Test func decadePagerRetriesTheSameOffsetAfterAFailedPage() async throws {
        let log = BrowseRequestLog()
        let requests = LibraryBrowseRequests(albums: { decade, sort, start, limit in
            let attempt = await log.page(decade: decade, sort: sort, start: start, limit: limit)
            if attempt == 2 { throw URLError(.notConnectedToInternet) }
            return (browseAlbums(start: start, count: 200), 3_000)
        })
        let pager = DecadeAlbumPager(requests: requests, decade: Decade(startYear: 1990), sort: .oldest)
        _ = try await pager.load()

        await #expect(throws: (any Error).self) { _ = try await pager.loadMore(near: "album-190") }
        let retried = try #require(try await pager.loadMore(near: "album-190"))

        #expect(retried.albums.count == 400)
        let pages = await log.pages
        #expect(pages.map(\.start) == [0, 200, 200])
    }
}

private actor BrowseRequestLog {
    struct Count: Sendable {
        let before: String?
        let after: String?
    }

    struct Page: Sendable {
        let decade: Decade
        let sort: DecadeAlbumSort
        let start: Int
        let limit: Int
    }

    var counts: [Count] = []
    var pages: [Page] = []

    func count(before: String?, after: String?) {
        counts.append(Count(before: before, after: after))
    }

    @discardableResult func page(decade: Decade, sort: DecadeAlbumSort, start: Int, limit: Int) -> Int {
        pages.append(Page(decade: decade, sort: sort, start: start, limit: limit))
        return pages.count
    }
}

private func browseAlbums(start: Int, count: Int, repeatsFirst: Bool = false) -> [AlbumSummary] {
    (start..<(start + count)).map { index in
        let id = repeatsFirst && index == start ? 0 : index
        return AlbumSummary(id: "album-\(id)", title: "Album \(id)", artist: "Artist", year: 1994)
    }
}
