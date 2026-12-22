import Foundation
import LyricsKit
import Testing

@testable import ServerKit

/// Lyrics on a plain Subsonic server get through a dropped connection as the ones on Jellyfin do.
@MainActor
@Suite(.patientLimit)
struct SubsonicLyricsLoaderTests {
    @Test func aDroppedConnectionIsTriedAgain() async {
        var answers: [Result<Lyrics?, any Error>] = [
            .failure(URLError(.networkConnectionLost)), .failure(URLError(.timedOut)), .success(song),
        ]
        var seen: [NowPlayingLyricsLoader.State] = []
        var loader: SubsonicLyricsLoader?
        loader = SubsonicLyricsLoader(
            fetch: { _, _ in
                if let state = loader?.state { seen.append(state) }
                return try answers.removeFirst().get()
            }, retryDelay: { _ in .milliseconds(1) }, isOnline: { true })
        await loader?.load(request(), connection: connection)
        // The dots stay through the first retry; after that it says it couldn't load them, and keeps trying.
        #expect(seen == [.loading, .loading, .failed])
        #expect(loader?.lyrics == song)
        try? await ResponseCache.shared.clear(accountID: account)
    }

    @Test func withoutANetworkItWaitsForOne() async {
        var answers: [Result<Lyrics?, any Error>] = [.failure(URLError(.notConnectedToInternet)), .success(nil)]
        var seen: [NowPlayingLyricsLoader.State] = []
        var loader: SubsonicLyricsLoader?
        loader = SubsonicLyricsLoader(
            fetch: { _, _ in
                if let state = loader?.state { seen.append(state) }
                return try answers.removeFirst().get()
            }, retryDelay: { _ in .milliseconds(1) }, isOnline: { false })
        await loader?.load(request(), connection: connection)
        #expect(seen == [.loading, .waiting])
        #expect(loader?.state == NowPlayingLyricsLoader.State.none)
    }

    @Test func aRefusalIsNotAskedAgain() async {
        var asked = 0
        let loader = SubsonicLyricsLoader(
            fetch: { _, _ in
                asked += 1
                throw URLError(.cannotParseResponse)
            }, retryDelay: { _ in .milliseconds(1) }, isOnline: { true })
        await loader.load(request(), connection: connection)
        #expect(asked == 1)
        #expect(loader.state == .failed)
    }

    private let account = UUID()
    private let song = Lyrics(
        timing: .line, lines: [LyricLine(id: 0, start: 1, end: 2, text: "A line")], sourceName: "your server")
    private let connection = MusicAccountConnection(
        SubsonicConnection(
            baseURL: URL(string: "https://music.example")!, username: "listener", credentials: .password("fixture")),
        deviceId: "device")

    private func request() -> SubsonicLyricsRequest {
        SubsonicLyricsRequest(
            itemID: "song", source: LibrarySourceID(accountID: account, musicConnection: connection), isEnabled: true,
            isOffline: false, networkRevision: 0)
    }
}
