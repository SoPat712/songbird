import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerPlaybackFailureTests {
    private func track(_ id: String, seconds: TimeInterval = 20) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Artist", duration: seconds, container: "flac")
    }

    private func specifications(
        _ tracks: [PlayableTrack], failing ids: Set<String>
    ) -> [String: PlayerTestSourceSpec] {
        Dictionary(
            tracks.map {
                ($0.id, PlayerTestSourceSpec(seconds: $0.duration ?? 20, failsToOpen: ids.contains($0.id)))
            }, uniquingKeysWith: { first, _ in first })
    }

    @Test(arguments: [false, true], [false, true])
    func nextDoesNotSkipAgainWhenServicingAPendingFailure(
        failsDuringResolution: Bool, duplicateSuccessor: Bool
    ) async throws {
        let songs = [track("broken"), track("next"), track(duplicateSuccessor ? "next" : "later")]
        let resolver = PlayerPendingFailureResolver(failsDuringResolution: failsDuringResolution)
        let fixture = try PlayerRegressionFixture(
            tracks: songs,
            sources: playerTestSources(specifications(songs, failing: failsDuringResolution ? [] : ["broken"])),
            sourceResolver: resolver
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        let firstEntryId = try #require(fixture.controller.queue.current?.id)
        let nextEntryId = try #require(fixture.controller.queue.continuePlaying.first?.id)
        let laterEntryId = try #require(fixture.controller.queue.continuePlaying.last?.id)
        try await playerEventually { resolver.resolved.contains("broken") && resolver.resolved.contains("next") }
        #expect(fixture.audio.currentTrack == songs[0])

        fixture.controller.next()
        try await fixture.audio.prepareForRendering()
        await fixture.controller.flushReporting()

        #expect(fixture.controller.queue.current?.id == nextEntryId)
        #expect(fixture.audio.currentTrack == songs[1])
        #expect(fixture.controller.queue.history.map(\.id) == [firstEntryId])
        #expect(fixture.controller.queue.continuePlaying.map(\.id) == [laterEntryId])
        #expect(await fixture.reporter.events.filter { $0.kind == .started }.map(\.trackId) == ["broken", "next"])
    }

    @Test(arguments: [false, true])
    func aCurrentStartFailureAdvancesExactlyOneEntry(failsDuringResolution: Bool) async throws {
        let songs = [track("UFO"), track("healthy"), track("later")]
        let failures: Set<String> = [songs[0].id]
        let resolver = PlayerFailureTestResolver(failing: failsDuringResolution ? failures : [])
        let fixture = try PlayerRegressionFixture(
            tracks: songs,
            sources: playerTestSources(specifications(songs, failing: failsDuringResolution ? [] : failures)),
            sourceResolver: resolver
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        let failedEntryId = try #require(fixture.controller.queue.current?.id)
        let nextEntryId = try #require(fixture.controller.queue.continuePlaying.first?.id)
        try await fixture.audio.prepareForRendering()

        #expect(fixture.controller.queue.current?.id == nextEntryId)
        #expect(fixture.audio.currentTrack == songs[1])
        #expect(fixture.controller.queue.history.map(\.id) == [failedEntryId])
        #expect(fixture.controller.queue.continuePlaying.map(\.track) == [songs[2]])
        #expect(fixture.controller.isPlaying)
        let failure = try #require(fixture.controller.playbackFailure)
        #expect(failure.message == "Couldn't play UFO. Skipped to the next song.")

        _ = try fixture.audio.render(frames: 4_410)
        try await fixture.audio.prepareForRendering()
        await fixture.controller.flushReporting()
        #expect(fixture.controller.playbackFailure == failure)
        #expect(fixture.controller.queue.current?.id == nextEntryId)
        #expect(fixture.controller.queue.history.map(\.id) == [failedEntryId])
        let starts = await fixture.reporter.events.filter { $0.kind == .started }
        #expect(starts.filter { $0.trackId == songs[1].id }.count == 1)
        #expect(!starts.contains { $0.trackId == songs[2].id })
    }

    @Test(arguments: [false, true])
    func threeConsecutiveStartFailuresPauseOnTheThirdEntry(failsDuringResolution: Bool) async throws {
        let songs = [track("UFO"), track("second"), track("third"), track("fourth"), track("healthy")]
        let failures = Set(songs.prefix(4).map(\.id))
        let resolver = PlayerFailureTestResolver(failing: failsDuringResolution ? failures : [])
        let fixture = try PlayerRegressionFixture(
            tracks: songs,
            sources: playerTestSources(specifications(songs, failing: failsDuringResolution ? [] : failures)),
            sourceResolver: resolver
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        let entries = [try #require(fixture.controller.queue.current)] + fixture.controller.queue.continuePlaying
        try await fixture.audio.prepareForRendering()

        #expect(fixture.controller.queue.current?.id == entries[2].id)
        #expect(fixture.controller.currentTrack == songs[2])
        #expect(fixture.controller.queue.history.map(\.id) == entries.prefix(2).map(\.id))
        #expect(fixture.controller.queue.continuePlaying.map(\.id) == entries.suffix(2).map(\.id))
        #expect(fixture.controller.status == .paused)
        #expect(!fixture.controller.isPlaying)
        #expect(fixture.controller.position == 0)
        #expect(fixture.audio.currentTrack == nil)
        let message = "Couldn't play UFO and the next 2 songs. Check your connection and try again."
        #expect(fixture.controller.lastError == message)
        #expect(fixture.controller.playbackFailure?.message == message)

        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current?.id == entries[2].id)
        #expect(fixture.controller.queue.history.count == 2)
    }

    /// A prepared next song that drops on the connection starts over before its turn. Its reports and quality label
    /// need the stream that plays, so the second try keeps the first one's session.
    @Test func aDroppedPreloadStartsOverInTheSameSession() async throws {
        let songs = ["first", "second"].map { PlayableTrack(id: $0, title: $0, artist: "Artist", duration: 2) }
        let resolver = PlayerStreamResolver(resolver: PlayerTestResolver())
        let openings = Mutex<[String]>([])
        let sources = PCMSourceFactory { source, _ in
            let isSecond = source.url.absoluteString.contains("second")
            let count = openings.withLock {
                $0.append(isSecond ? "second" : "first")
                return $0.filter { $0 == "second" }.count
            }
            if isSecond, count == 1 { throw ProgressiveDecoder.Failure.network("Dropped") }
            return PlayerTestPCMSource(seconds: 2)
        }
        let fixture = try PlayerRegressionFixture(tracks: songs, sources: sources, resolver: resolver)
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        let session = try #require(resolver.next)
        try await fixture.audio.prepareForRendering()
        #expect(openings.withLock { $0 } == ["first", "second", "second"])
        _ = try fixture.audio.render(frames: 3 * 44_100)

        #expect(fixture.controller.currentTrack?.id == "second")
        #expect(fixture.controller.playbackFailure == nil)
        #expect(resolver.current === session)
        #expect(session.method != nil)
    }

    /// A full iPhone fails every song alike: three were skipped, and the message blamed the connection.
    @Test func aFullIPhoneTriesOnceMoreAndThenSaysSoWithoutSkipping() async throws {
        let songs = [track("first"), track("second")]
        let openings = Mutex(0)
        let sources = PCMSourceFactory { source, _ in
            guard source.url.absoluteString.contains("first") else { return PlayerTestPCMSource(seconds: 20) }
            openings.withLock { $0 += 1 }
            throw StreamCache.Failure.storageFull
        }
        let fixture = try PlayerRegressionFixture(tracks: songs, sources: sources)
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try? await fixture.audio.prepareForRendering()
        try await playerEventually { fixture.audio.currentTrack?.id == "first" }
        try? await fixture.audio.prepareForRendering()
        try await playerEventually { fixture.controller.playbackFailure != nil }

        #expect(openings.withLock { $0 } == 2)
        #expect(fixture.controller.currentTrack?.id == "first")
        #expect(fixture.controller.status == .paused)
        #expect(!fixture.controller.isPlaying)
        #expect(
            fixture.controller.playbackFailure?.message
                == "This iPhone is out of storage. Free up some space, then press play.")
    }

    @Test func playingASongResetsTheFailureCountBeforeAFailedPreloadBecomesCurrent() async throws {
        let songs = [
            track("broken-1"), track("broken-2"), track("healthy", seconds: 1),
            track("broken-3"), track("broken-4"), track("broken-5"), track("later"),
        ]
        let failures = Set(songs.filter { $0.id.hasPrefix("broken-") }.map(\.id))
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: playerTestSources(specifications(songs, failing: failures))
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.currentTrack == songs[2])
        #expect(fixture.controller.isPlaying)

        _ = try fixture.audio.render(frames: 44_100)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.currentTrack == songs[5])
        #expect(fixture.controller.queue.history.map(\.track) == Array(songs.prefix(5)))
        #expect(fixture.controller.queue.continuePlaying.map(\.track) == [songs[6]])
        #expect(fixture.controller.status == .paused)
        #expect(!fixture.controller.isPlaying)
        #expect(
            fixture.controller.lastError
                == "Couldn't play broken-3 and the next 2 songs. Check your connection and try again.")
    }

    @Test func aFailedSongSkipsPastRepeatOne() async throws {
        let songs = [track("broken"), track("healthy"), track("later")]
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: playerTestSources(specifications(songs, failing: [songs[0].id]))
        )
        defer { fixture.cleanUp() }
        fixture.controller.setRepeat(.one)
        fixture.controller.play(songs)
        let nextEntryId = try #require(fixture.controller.queue.continuePlaying.first?.id)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current?.id == nextEntryId)
        #expect(fixture.audio.currentTrack == songs[1])
        #expect(fixture.controller.queue.history.map(\.track) == [songs[0]])
        #expect(fixture.controller.queue.continuePlaying.map(\.track) == [songs[2]])
        #expect(fixture.controller.isPlaying)
    }

    @Test func aFailedSongWaitsForTheNextContextPage() async throws {
        let songs = [track("broken"), track("healthy")]
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: playerTestSources(specifications(songs, failing: [songs[0].id]))
        )
        defer { fixture.cleanUp() }
        fixture.controller.play([songs[0]])
        fixture.controller.setContextLoading(true)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.status == .buffering)
        #expect(fixture.controller.isPlaying)
        #expect(fixture.controller.queue.history.isEmpty)
        #expect(fixture.controller.playbackFailure?.message == "Couldn't play broken.")

        fixture.controller.appendToContext([songs[1]])
        fixture.controller.setContextLoading(false)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.currentTrack == songs[1])
        #expect(fixture.controller.queue.history.map(\.track) == [songs[0]])
        #expect(fixture.controller.isPlaying)
    }

    @Test func resumingAfterThreeFailuresRetriesTheRetainedEntry() async throws {
        let songs = [track("first"), track("second"), track("third"), track("later")]
        let openings = Mutex(0)
        let base = playerTestSources(specifications(songs, failing: Set(songs.prefix(2).map(\.id))))
        let sources = PCMSourceFactory { source, startAt in
            if case .file(let url, _, _) = source, url.lastPathComponent == "third" {
                let attempt = openings.withLock { count in
                    count += 1
                    return count
                }
                if attempt == 1 { throw PlayerTestError.opening }
            }
            return try base.open(source, startAt)
        }
        let fixture = try PlayerRegressionFixture(tracks: songs, sources: sources)
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        let failedEntryId = try #require(fixture.controller.queue.current?.id)
        #expect(fixture.controller.currentTrack == songs[2])
        #expect(fixture.controller.status == .paused)

        fixture.controller.resume()
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current?.id == failedEntryId)
        #expect(fixture.audio.currentTrack == songs[2])
        #expect(fixture.controller.queue.history.map(\.track) == Array(songs.prefix(2)))
        #expect(fixture.controller.isPlaying)
        #expect(fixture.controller.lastError == nil)
        #expect(openings.withLock { $0 } == 2)
    }

    @Test func repeatedFailuresWithTheSameMessageHaveDistinctAlertIdentities() async throws {
        let song = track("UFO")
        let fixture = try PlayerRegressionFixture(
            tracks: [song], sources: playerTestSources(specifications([song], failing: [song.id]))
        )
        defer { fixture.cleanUp() }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        let first = try #require(fixture.controller.playbackFailure)
        fixture.controller.resume()
        try await fixture.audio.prepareForRendering()
        let retry = try #require(fixture.controller.playbackFailure)
        #expect(first.message == "Couldn't play UFO.")
        #expect(retry.message == first.message)
        #expect(retry.id != first.id)
        #expect(fixture.controller.queue.history.isEmpty)
    }
}

@MainActor
private final class PlayerPendingFailureResolver: StreamResolving {
    private(set) var resolved: Set<String> = []
    private let failsDuringResolution: Bool

    init(failsDuringResolution: Bool) {
        self.failsDuringResolution = failsDuringResolution
    }

    func source(for track: PlayableTrack) async throws -> StreamSource {
        defer { resolved.insert(track.id) }
        if failsDuringResolution, track.id == "broken" { throw PlayerTestError.opening }
        return .file(url: URL(filePath: "/Player pending failure tests/\(track.id)"), headers: [:], container: "pcm")
    }
}

private actor PlayerFailureTestResolver: StreamResolving {
    private let failing: Set<String>

    init(failing: Set<String>) {
        self.failing = failing
    }

    func source(for track: PlayableTrack) async throws -> StreamSource {
        if failing.contains(track.id) { throw PlayerTestError.opening }
        return .file(url: URL(filePath: "/Player failure tests/\(track.id)"), headers: [:], container: "pcm")
    }
}
