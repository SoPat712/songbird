import Foundation
import Observation
import SongbirdModels

/// What a playlist's page has of its songs.
struct PlaylistPageSongs: Equatable, Sendable {
    var entries: [PlaylistDetail.Entry] = []
    /// The server gave them, from the playlist's first song on. Before that the page shows a copy from last time, and in
    /// a reversed order only the playlist's end.
    var isLoaded = false
    /// No page is left to load after these.
    var hasLastPage = false

    var isWhole: Bool { isLoaded && hasLastPage }

    /// From which place on the playlist has to be read until all its songs are known; nil when the page has them all.
    var firstUnknown: Int? {
        guard isLoaded else { return 0 }
        return hasLastPage ? nil : entries.count
    }
}

/// Which songs a playlist has. The page may show only a part of a long one, and a song missing there could be added a
/// second time: nothing counts as missing before the whole playlist was read.
@MainActor
@Observable
final class PlaylistKnownSongs {
    /// Those known so far.
    private(set) var songs = PlaylistSongSet()
    @ObservationIgnored private var page = PlaylistPageSongs()
    @ObservationIgnored private var isComplete = false
    @ObservationIgnored private var reading: Task<Void, any Error>?
    /// Rises with every start, so that an answer about the songs before it is dropped.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private let read: @MainActor (_ startIndex: Int) async throws -> [PlayableTrack]

    /// `read` gives the songs from a place in the playlist to its end.
    init(read: @escaping @MainActor (_ startIndex: Int) async throws -> [PlayableTrack]) {
        self.read = read
    }

    /// Begins again with what the page has now. Nothing is asked of the server before someone wants to know.
    func start(from page: PlaylistPageSongs) {
        self.page = page
        songs = PlaylistSongSet()
        isComplete = false
        reading = nil
        revision += 1
    }

    func has(_ song: PlayableTrack) async throws -> Bool {
        try await readAll()
        return songs.holds(song)
    }

    /// Returns once every song is known. All who ask meanwhile share one reading; after a failure the next asks again.
    func readAll() async throws {
        while !isComplete {
            let revision = revision
            let current = reading ?? begin()
            reading = current
            let result = await current.result
            guard revision == self.revision else { continue }
            reading = nil
            try result.get()
        }
    }

    private func begin() -> Task<Void, any Error> {
        let (page, revision) = (page, revision)
        return Task {
            let shown = await Self.songSet(of: page.entries, and: [])
            guard revision == self.revision else { return }
            songs = shown
            if let start = page.firstUnknown {
                let rest = try await read(start)
                // Read from its beginning, the playlist may have lost songs the saved copy still shows.
                let all = await Self.songSet(of: start == 0 ? [] : page.entries, and: rest)
                guard revision == self.revision else { return }
                songs = all
            }
            isComplete = true
        }
    }

    /// Off the main thread: a playlist can have thousands of songs.
    private static func songSet(of entries: [PlaylistDetail.Entry], and rest: [PlayableTrack]) async -> PlaylistSongSet
    {
        await Task.detached(priority: .userInitiated) { PlaylistSongSet(entries.map(\.song.track) + rest) }.value
    }
}
