import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels
import Testing

@testable import Player

/// Low data mode's two pure rules: a cover at half its width, and the smaller of two stream qualities.
struct DataSaverTests {
    @Test func aCoverIsAskedAtHalfItsWidthOnce() throws {
        let cover = try #require(
            URL(string: "https://music.example.com/Items/abc/Images/Primary?standin=0&fillWidth=600&quality=90&tag=t1"))
        let small = try #require(DataSaver.smallCover(cover))
        #expect(
            small.absoluteString
                == "https://music.example.com/Items/abc/Images/Primary?standin=0&fillWidth=300&quality=90&tag=t1")
        // Already small, or no width in the address: left alone.
        #expect(DataSaver.smallCover(small) == nil)
        #expect(DataSaver.smallCover(try #require(URL(string: "https://music.example.com/cover.jpg"))) == nil)
    }

    /// The quality a slow line falls back to is asked as AAC, which the server sends as an ADTS stream.
    @Test func theSmallestStreamIsAskedAsAAC() async throws {
        let connection = JellyfinConnection(
            baseURL: try #require(URL(string: "https://music.example.com")), authorization: "token",
            deviceId: "device", userId: "user", isAllstarr: false
        )
        let track = PlayableTrack(id: "song-1", title: "Song", artist: "Artist", container: "flac")
        let small = try await JellyfinStreamResolver(
            connection: connection, settings: StreamingQualitySettings(onWiFi: .smallest, onCellular: .smallest),
            networkKind: { .wifi }
        ).source(for: track)
        let asked = small.url.absoluteString
        #expect(asked.contains("/Audio/song-1/stream.aac?"))
        #expect(
            asked.contains("container=aac") && asked.contains("audioCodec=aac") && asked.contains("audioBitRate=64000"))

        let low = try await JellyfinStreamResolver(
            connection: connection, settings: StreamingQualitySettings(onWiFi: .low, onCellular: .low),
            networkKind: { .wifi }
        ).source(for: track)
        #expect(low.url.absoluteString.contains("/Audio/song-1/stream.mp3?"))
        #expect(low.url.absoluteString.contains("audioBitRate=128000"))
    }

    @MainActor
    @Test func theSmallerQualityIsTheOneThatTakesLessData() {
        #expect(PlayerStreamResolver.smaller(.original, .low) == .low)
        #expect(PlayerStreamResolver.smaller(.low, .original) == .low)
        #expect(PlayerStreamResolver.smaller(.normal, .low) == .low)
        // The listener's own smaller choice wins over the mode's.
        #expect(PlayerStreamResolver.smaller(.smallest, .low) == .smallest)
    }
}
