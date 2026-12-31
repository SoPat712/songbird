import Foundation
import LyricsKit
import SongbirdModels

/// Looks up the next song or two on LRCLIB while one plays, so their lyrics are there when they start.
@MainActor
public final class LrclibPrefetcher {
    private var songs: [LrclibSong] = []
    /// The songs already looked up. The list empties at every pause, and coming back it asked the server again.
    private var settled: Set<LrclibSong> = []
    private(set) var task: Task<Void, Never>?
    private let lrclib: LrclibLyrics
    private let delay: Duration

    public convenience init() { self.init(lrclib: .shared) }

    /// The delay lets the server's own lyrics come first (`LyricsPrefetcher`), and a quick run through the queue ask for
    /// nothing.
    init(lrclib: LrclibLyrics, delay: Duration = .seconds(5)) {
        self.lrclib = lrclib
        self.delay = delay
    }

    isolated deinit { task?.cancel() }

    /// - Parameters:
    ///   - songs: The songs coming up; empty while nothing plays.
    ///   - serverLyrics: What the server has for a song, by its id. LRCLIB is only asked where that isn't enough.
    public func update(
        songs: [LrclibSong], serverLyrics: @escaping @MainActor (_ itemID: String) async throws -> Lyrics?
    ) {
        guard songs != self.songs else { return }
        self.songs = songs
        task?.cancel()
        task = nil
        guard !songs.isEmpty else { return }
        task = Task { [weak self, lrclib, delay] in
            do {
                try await Task.sleep(for: delay)
                guard !DataSaver.isOn else { return }
                for song in songs.prefix(2) where self?.settled.contains(song) == false {
                    if await lrclib.isKnown(song) { continue }
                    let own = try await serverLyrics(song.itemID)
                    try Task.checkCancellation()
                    try await lrclib.lookUp(song, beside: own)
                    self?.settled.insert(song)
                }
            } catch {
                // They are looked for again when they play.
            }
        }
    }
}
