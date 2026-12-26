import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels
import Testing

@testable import ServerKit

struct MusicLibraryMergeTests {
    @Test func forwardTakesTheFirstHeadAndTheEarlierLibraryOnATie() {
        let runs = [
            MergedRun(items: [1, 4, 4, 9], reachesEnd: true),
            MergedRun(items: [2, 4, 7], reachesEnd: true),
        ]
        let merged = MusicLibraryMerge.forward(runs, limit: 5, precedes: { $0 < $1 })
        #expect(merged.items == [1, 2, 4, 4, 4])
        #expect(merged.taken == [3, 2])
    }

    @Test func forwardStopsWhereALibrarysNextItemIsNotKnownYet() {
        let runs = [
            MergedRun(items: [1, 2], reachesEnd: false),
            MergedRun(items: [3, 4], reachesEnd: true),
        ]
        let merged = MusicLibraryMerge.forward(runs, limit: 4, precedes: { $0 < $1 })
        #expect(merged.items == [1, 2])
        #expect(merged.taken == [2, 0])
    }

    @Test func backwardMirrorsForward() {
        let runs = [
            MergedRun(items: [1, 4, 4, 9], reachesEnd: true),
            MergedRun(items: [2, 4, 7], reachesEnd: true),
        ]
        let all = MusicLibraryMerge.forward(runs, limit: .max, precedes: { $0 < $1 }).items
        let back = MusicLibraryMerge.backward(runs, limit: 4, precedes: { $0 < $1 })
        #expect(back.items == Array(all.suffix(4)))
        #expect(back.taken == [2, 2])
    }

    @Test func searchResultsTakeEachLibraryInTurn() {
        #expect(MusicLibraryMerge.interleaved([["a1", "a2", "a3"], [], ["c1"]]) == ["a1", "c1", "a2", "a3"])
    }

    @Test(arguments: [
        (200, [300, 100], [150, 50]),
        (2, [1, 1, 1], [1, 1, 0]),
        (2, [2, 1], [1, 1]),
        (200, [5, 0], [5, 0]),
        (200, [0, 0], [0, 0]),
        (10, [7, 3, 0], [7, 3, 0]),
        (7, [1000, 10, 1], [7, 0, 0]),
    ])
    func shuffleSharesFollowSongCounts(count: Int, songCounts: [Int], shares: [Int]) {
        let result = MusicLibraryMerge.sampleShares(of: count, counts: songCounts)
        #expect(result == shares)
        #expect(result.reduce(0, +) == min(count, songCounts.reduce(0, +)))
        #expect(zip(result, songCounts).allSatisfy { $0 <= $1 })
    }
}

/// Three chosen libraries with uneven sizes, in the server's order by name: Music has seven songs,
/// Family music three and Audiobooks none.
@Suite(.serialized)
struct MusicLibraryMergedPagingTests {
    private static let libraries: [String: [MergeSong]] = [
        "music": ["apple", "cartographer", "delta", "harbor", "kindling", "meadow", "river"].map { MergeSong(id: $0) },
        "family": ["banjo", "lullaby", "zephyr"].map { MergeSong(id: $0) },
        "audiobooks": [],
    ]
    private static let merged = [
        "apple", "banjo", "cartographer", "delta", "harbor", "kindling", "lullaby", "meadow", "river", "zephyr",
    ]

    private func library(
        _ transport: MergeTestTransport, ids: [String] = ["music", "family", "audiobooks"],
        server: URL = MusicLibraryMergedPagingTests.freshServer()
    ) -> JellyfinLibrary {
        JellyfinLibrary(
            connection: JellyfinConnection(
                baseURL: server, authorization: "test-authorization",
                deviceId: "device", userId: "listener", isAllstarr: false, musicLibraryIds: ids
            ), transport: transport)
    }

    /// A fresh address per test keeps each list's positions to itself.
    private static func freshServer() -> URL {
        URL(string: "https://\(UUID().uuidString.lowercased()).example")!
    }

    @Test func pagesComeInOneOrderAcrossLibraries() async throws {
        let transport = MergeTestTransport(libraries: Self.libraries)
        let library = library(transport)
        var ids: [String] = []
        var sizes: [Int] = []
        while true {
            let page = try await library.songs(sort: .title, startIndex: ids.count, limit: 3)
            #expect(page.total == 10)
            if page.songs.isEmpty { break }
            sizes.append(page.songs.count)
            ids += page.songs.map(\.id)
        }
        #expect(ids == Self.merged)
        #expect(sizes == [3, 3, 3, 1])
        // Each library is read side by side, asked for its sort names, and never twice for one song.
        let requests = await transport.requests
        #expect(Set(requests.compactMap(\.parentId)) == ["music", "family", "audiobooks"])
        #expect(requests.allSatisfy { $0.values("fields").contains("SortName") })
        let read = requests.reduce(0) { $0 + $1.returned }
        #expect(read <= 10 + 3 * 2)
    }

    @Test func titlesDecideWhateverTheirDiscTrackCaseAndAccents() async throws {
        // A song's sort name on a Jellyfin server begins with its disc and track number.
        let transport = MergeTestTransport(libraries: [
            "music": [
                MergeSong(id: "e", sortName: "0001 - 0009 - Émile", name: "Émile"),
                MergeSong(id: "z", sortName: "0001 - 0001 - zebra", name: "zebra"),
            ],
            "family": [
                MergeSong(id: "a", sortName: "0002 - 0004 - Apple", name: "Apple"),
                MergeSong(id: "o", sortName: "0001 - 0002 - Ölfarbe", name: "Ölfarbe"),
            ],
        ])
        let page = try await library(transport, ids: ["music", "family"]).songs(sort: .title, startIndex: 0, limit: 10)
        #expect(page.songs.map(\.id) == ["a", "e", "o", "z"])
    }

    /// The two ways servers have sorted a title that begins with a bracket.
    @Test(arguments: [
        (SongTitleOrder.words, ["99", "banjo", "just", "kite", "river"]),
        (SongTitleOrder.folded, ["just", "99", "banjo", "kite", "river"]),
    ])
    func librariesMergeInTheOrderTheServerHasThem(order: SongTitleOrder, merged: [String]) async throws {
        let transport = MergeTestTransport(
            libraries: [
                "music": [
                    MergeSong(id: "99", name: "99 Problems"), MergeSong(id: "just", name: "(Just One) Touch"),
                    MergeSong(id: "river"),
                ],
                "family": [MergeSong(id: "banjo"), MergeSong(id: "kite")],
            ], order: order)
        let library = library(transport, ids: ["music", "family"])
        let page = try await library.songs(sort: .title, startIndex: 0, limit: 10)
        #expect(page.songs.map(\.id) == merged)
        #expect(try await library.songOffset(before: "K") == 3)
        let jump = try await library.songs(sort: .title, startIndex: 3, limit: 10)
        #expect(jump.songs.map(\.id) == ["kite", "river"])
    }

    @Test func letterOffsetsAddUpAndEachLibraryResumesAtItsOwn() async throws {
        let transport = MergeTestTransport(libraries: Self.libraries)
        let library = library(transport)
        _ = try await library.songs(sort: .title, startIndex: 0, limit: 3)
        let offset = try await library.songOffset(before: "M")
        #expect(offset == 5 + 2 + 0)

        await transport.reset()
        let jump = try await library.songs(sort: .title, startIndex: offset, limit: 3)
        #expect(jump.songs.map(\.id) == ["meadow", "river", "zephyr"])
        #expect(jump.total == 10)
        let starts = await transport.requests.reduce(into: [String: Int]()) { $0[$1.parentId ?? ""] = $1.startIndex }
        #expect(starts == ["music": 5, "family": 2, "audiobooks": 0])

        // Scrolling up from the jump reads each library back from its own offset.
        let earlier = try await library.songs(sort: .title, startIndex: offset - 3, limit: 3)
        #expect(earlier.songs.map(\.id) == ["harbor", "kindling", "lullaby"])
        let first = try await library.songs(sort: .title, startIndex: 0, limit: 4)
        #expect(first.songs.map(\.id) == Array(Self.merged.prefix(4)))
    }

    @Test func aPositionTheListHasNotHandedOutIsReachedByReadingOn() async throws {
        let transport = MergeTestTransport(libraries: Self.libraries)
        let server = Self.freshServer()
        let page = try await library(transport, server: server).songs(sort: .title, startIndex: 5, limit: 3)
        #expect(page.songs.map(\.id) == Array(Self.merged[5..<8]))
        // Playback loading the rest with its own copy of the library carries on from the same positions.
        await transport.reset()
        let next = try await library(transport, server: server).songs(sort: .title, startIndex: 8, limit: 3)
        #expect(next.songs.map(\.id) == ["river", "zephyr"])
        #expect(await transport.requests.reduce(0) { $0 + $1.returned } == 0)
    }

    @Test func theLastPageBeforeTheEndReadsBackFromTheTotals() async throws {
        let transport = MergeTestTransport(libraries: Self.libraries)
        let library = library(transport)
        _ = try await library.songs(sort: .title, startIndex: 0, limit: 3)
        let last = try await library.songs(sort: .title, startIndex: 7, limit: 3)
        #expect(last.songs.map(\.id) == ["meadow", "river", "zephyr"])
    }

    @Test func aHomeRowTakesTheNewestAcrossLibraries() async throws {
        let transport = MergeTestTransport(libraries: [
            "music": [100, 90, 80, 70, 60, 50, 40, 30].enumerated().map { MergeSong(id: "m\($0)", played: $1) },
            "family": [95, 85, 75, 65, 55, 45, 35, 25].enumerated().map { MergeSong(id: "f\($0)", played: $1) },
        ])
        let recent = try await library(transport, ids: ["music", "family"]).homeRecentPlays()
        #expect(recent.map(\.song.id) == ["m0", "f0", "m1", "f1", "m2", "f2", "m3", "f3", "m4", "f4"])
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.values("limit") == ["10"] && $0.values("sortBy") == ["DatePlayed"] })
    }

    @Test func countsAreEachLibrarysAddedUp() async throws {
        let transport = MergeTestTransport(libraries: Self.libraries)
        let overview = await library(transport).libraryOverview()
        #expect(overview.counts.songs == 10)
        #expect(overview.counts.artists == 10)
    }

    @Test func shuffleSamplesEachLibraryByItsSongCount() async throws {
        let transport = MergeTestTransport(libraries: [
            "music": (0..<30).map { MergeSong(id: "m\($0)") },
            "family": (0..<10).map { MergeSong(id: "f\($0)") },
        ])
        let start = try await library(transport, ids: ["music", "family"]).shuffleStart(limit: 8)
        #expect(start.songs.filter { $0.id.hasPrefix("m") }.count == 6)
        #expect(start.songs.filter { $0.id.hasPrefix("f") }.count == 2)
        #expect(start.total == 40)
        // The rest loads from the start of the list, skipping the sampled songs.
        #expect(start.nextStartIndex == 0)
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.values("sortBy") == ["Random"] && $0.values("limit") == ["8"] })
    }

    @Test func aGenreSamplesEachLibraryAndNamesComeOnce() async throws {
        let transport = MergeTestTransport(libraries: [
            "music": (0..<30).map { MergeSong(id: "m\($0)", name: $0 == 0 ? "Jazz" : "Acid jazz") },
            "family": (0..<10).map { MergeSong(id: "f\($0)", name: $0 == 0 ? "Jazz" : "Swing") },
        ])
        let library = library(transport, ids: ["music", "family"])
        let songs = try await library.genreSongs(named: "Jazz", limit: 8)
        #expect(songs.filter { $0.id.hasPrefix("m") }.count == 6)
        #expect(songs.filter { $0.id.hasPrefix("f") }.count == 2)
        #expect(await transport.requests.allSatisfy { $0.values("enableTotalRecordCount") == ["true"] })
        let names = try await library.musicGenres(matching: "jazz", limit: 3)
        #expect(names == ["Jazz", "Acid jazz", "Swing"])
    }

    @Test(arguments: [[], ["family"]])
    func allLibrariesAndOneKeepTheirSingleRequest(ids: [String]) async throws {
        let transport = MergeTestTransport(libraries: Self.libraries)
        let library = library(transport, ids: ids)
        _ = try await library.songs(sort: .title, startIndex: 0, limit: 3)
        _ = try await library.songOffset(before: "M")
        _ = try await library.shuffleStart(limit: 3)
        let requests = await transport.requests
        #expect(requests.count == 3)
        #expect(requests.allSatisfy { $0.parentId == ids.first })
        // The letter needs nothing but titles.
        #expect(requests.map { $0.values("fields") } == [["MediaSources"], [], ["MediaSources"]])
        #expect(requests.allSatisfy { $0.values("sortBy") == ["Name", "Album", "SortName"] })
    }
}

struct MusicLibraryChoiceRuleTests {
    private let listed = [
        MusicLibrary(id: "music", name: "Music"),
        MusicLibrary(id: "family", name: "Family music"),
        MusicLibrary(id: "audiobooks", name: "Audiobooks"),
    ]

    @Test func allMusicLibrariesClearsTheOthers() {
        #expect(MusicLibraryChoices.choosing(nil, in: [listed[0], listed[2]], listed: listed) == [])
    }

    @Test func librariesTurnOnAndOffInTheListedOrder() {
        var chosen = MusicLibraryChoices.choosing(listed[2], in: [], listed: listed)
        #expect(chosen == [listed[2]])
        chosen = MusicLibraryChoices.choosing(listed[0], in: chosen, listed: listed)
        #expect(chosen == [listed[0], listed[2]])
        chosen = MusicLibraryChoices.choosing(listed[2], in: chosen, listed: listed)
        #expect(chosen == [listed[0]])
    }

    @Test func turningOffTheLastLibraryGoesBackToAll() {
        #expect(MusicLibraryChoices.choosing(listed[1], in: [listed[1]], listed: listed) == [])
    }

    @Test func aChosenLibraryTheListCouldNotLoadStays() {
        let old = MusicLibrary(id: "old", name: "Old music")
        #expect(MusicLibraryChoices.libraries([], keeping: [old]) == [old])
        #expect(MusicLibraryChoices.libraries(listed, keeping: [listed[1], old]) == [old] + listed)
    }

    @Test func theSettingsRowNamesTheChoice() {
        #expect(MusicLibraryChoices.name([]) == "All music libraries")
        #expect(MusicLibraryChoices.name([listed[0]]) == "Music")
        #expect(MusicLibraryChoices.name([listed[0], listed[2]]) == "Music + Audiobooks")
        #expect(MusicLibraryChoices.name(listed) == "3 libraries")
    }

    @Test func theFootnoteSaysWhatIsCovered() {
        #expect(MusicLibraryChoices.footnote([]).contains("every music library"))
        let footnote = MusicLibraryChoices.footnote([listed[0], listed[2]])
        #expect(footnote.contains("Music") && footnote.contains("Audiobooks") && !footnote.contains("Family"))
    }
}

private struct MergeSong {
    let id: String
    var sortName: String
    var name: String
    var played: Int?

    init(id: String, sortName: String? = nil, name: String? = nil, played: Int? = nil) {
        self.id = id
        self.sortName = sortName ?? id
        self.name = name ?? id.capitalized
        self.played = played
    }
}

private struct MergeRequest: Sendable {
    let query: [(String, String)]
    let returned: Int

    var parentId: String? { values("parentId").first }
    var startIndex: Int { values("startIndex").first.flatMap(Int.init) ?? 0 }

    func values(_ name: String) -> [String] {
        query.filter { $0.0 == name }.map(\.1)
    }
}

/// Serves each library's songs the way the server does: in its sort, from its start index, with its total,
/// and with sort names only when asked for them.
private actor MergeTestTransport: ClientTransport {
    private let libraries: [String: [MergeSong]]
    private let order: SongTitleOrder
    private(set) var requests: [MergeRequest] = []

    init(libraries: [String: [MergeSong]], order: SongTitleOrder = .words) {
        self.libraries = libraries
        self.order = order
    }

    func reset() { requests = [] }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let query = (URLComponents(string: request.path ?? "")?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        func values(_ name: String) -> [String] { query.filter { $0.0 == name }.map(\.1) }
        let parent = values("parentId").first
        var songs = parent.map { libraries[$0] ?? [] } ?? libraries.keys.sorted().flatMap { libraries[$0] ?? [] }
        let descending = values("sortOrder").first == "Descending"
        switch values("sortBy").first {
        case "Name":
            songs.sort { order.key($0.name).utf8.lexicographicallyPrecedes(order.key($1.name).utf8) != descending }
        case "SortName": songs.sort { $0.sortName.utf8.lexicographicallyPrecedes($1.sortName.utf8) != descending }
        case "DatePlayed": songs.sort { (($0.played ?? 0) < ($1.played ?? 0)) != descending }
        default: break
        }
        let start = values("startIndex").first.flatMap(Int.init) ?? 0
        let limit = values("limit").first.flatMap(Int.init) ?? songs.count
        let page = Array(songs.dropFirst(start).prefix(limit))
        requests.append(MergeRequest(query: query, returned: page.count))
        let sendsSortNames = values("fields").contains("SortName")
        let items = page.map { song -> [String: Any] in
            var item: [String: Any] = ["Id": song.id, "Name": song.name, "Type": "Audio"]
            if sendsSortNames { item["SortName"] = song.sortName }
            if let played = song.played {
                item["UserData"] = [
                    "PlayCount": 1,
                    "LastPlayedDate": Date(timeIntervalSince1970: 1_800_000_000 + Double(played) * 60).ISO8601Format(),
                ]
            }
            return item
        }
        let json = try JSONSerialization.data(withJSONObject: ["Items": items, "TotalRecordCount": songs.count])
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(json))
    }
}
