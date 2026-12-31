import AVFAudio
import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine

/// One connection per song: an opening that would read the file's end, and an original whose
/// header gives no length (as a FLAC written while streaming does), carry on with the first request;
/// a response that has sent its last byte is over even if the server leaves it open; and a seek into
/// what's already on the phone asks the server for nothing.
@Suite(.patientLimit)
struct StreamConnectionTests {
    private static let sampleRate = StreamDecoderTests.sampleRate
    private static let frameCount = Int(StreamDecoderTests.frameCount)

    // MARK: Openings

    @Test func anMP3WithATagAtItsEndOpensAndPlaysOnItsFirstConnection() async throws {
        var data = try ProgressiveDecoderTests.fixture()
        data.append(contentsOf: Array("TAG".utf8) + [UInt8](repeating: 0x20, count: 125))
        let path = "/Audio/tagged-\(UUID().uuidString)/stream.mp3"
        // The first 128 KB arrive, then the rest waits, as on a slow connection: the tag at the end is far off.
        let url = ControlledStreamServer.register(data, path: path, initialBytes: 128 * 1024, declaresLength: true)
        defer { ControlledStreamServer.finish(path) }
        let cache = try StreamCache(
            url: url, configuration: ControlledStreamServer.configuration, jumpDistance: 16 * 1024)
        defer { cache.cancel() }
        cache.start()

        let (source, read) = try await Task.detached {
            let source = try SeekableFileSource(cache: cache, container: "mp3")
            let first = try #require(try source.read(maxFrames: 512))
            expectTone(first, at: 0, tolerance: 0.05)
            return (source, Int(first.frameLength))
        }.value
        #expect(source.lengthInFrames == Int64(ProgressiveDecoderTests.frameCount))
        #expect(ControlledStreamServer.requests(path).count == 1)

        // The rest arrives on the same connection, and the tag plays as nothing.
        ControlledStreamServer.finish(path)
        let frames = try await Task.detached {
            var frames = read
            while let buffer = try source.read(maxFrames: 8192) { frames += Int(buffer.frameLength) }
            return frames
        }.value
        #expect(frames == ProgressiveDecoderTests.frameCount)
        #expect(ControlledStreamServer.requests(path).count == 1)
    }

    @Test func aResponseLeftOpenAfterItsLastByteIsOverAndItsConnectionCloses() async throws {
        let body = Data((0..<(300 * 1024)).map { UInt8(truncatingIfNeeded: ($0 &* 5) ^ ($0 >> 6)) })
        let path = "/left-open-\(UUID().uuidString)"
        let url = RangeServer.register(body, path: path, leavesOpen: true)
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let completion = CompletionRecorder()
        let cache = try StreamCache.withCompletion({ completion.record($0) }) {
            try StreamCache(url: url, directory: directory, configuration: RangeServer.configuration)
        }
        defer { cache.cancel() }
        cache.start()

        #expect(await completion.first() == body)
        // The cache closes the connection the server left open, instead of it lingering for the song.
        #expect(await waitForReconnectEvent { RangeServer.openConnections(path) == 0 })
        #expect(RangeServer.cancellations(path) == 1)
        #expect(RangeServer.requestedRanges(path) == ["bytes=0-"])
        #expect(try await read(cache, at: body.count - 1024, count: 4096) == body.suffix(1024))
    }

    @Test func anOriginalWithNoLengthInItsHeaderPlaysToItsEndOnItsFirstConnection() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try Self.streamingFLAC(StreamDecoderTests.encodedTone(.flac))
        let path = "/Audio/ext-\(UUID().uuidString)/stream"
        // Every byte arrives, but the server never ends the response.
        let url = RangeServer.register(data, path: path, leavesOpen: true)
        let completion = CompletionRecorder()
        let frames = try await Task.detached {
            try Self.withSource(url: url, directory: directory, completion: completion) { source in
                #expect(source is ProgressiveDecoder)
                #expect(source.knownLengthInFrames == nil)
                let first = try #require(try source.read(maxFrames: 512))
                expectTone(first, at: 0)
                var frames = Int(first.frameLength)
                while let buffer = try source.read(maxFrames: 8192) { frames += Int(buffer.frameLength) }
                #expect(try source.read(maxFrames: 512) == nil)
                return frames
            }
        }.value
        #expect(Self.isWholeSong(frames))
        #expect(RangeServer.requestedRanges(path) == ["bytes=0-"])
        // The server's own file joins the song cache, and the connection is closed.
        #expect(await completion.first() == data)
        #expect(completion.count == 1)
        #expect(await waitForReconnectEvent { RangeServer.openConnections(path) == 0 })
    }

    @Test func aStartPartWayThroughAnOriginalWithNoLengthReplacesTheFirstConnection() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/ext-\(UUID().uuidString)/stream"
        // Each response sends every byte and stays open, so cancelling one shows.
        let url = RangeServer.register(
            try Self.streamingFLAC(StreamDecoderTests.encodedTone(.flac)), path: path, leavesOpen: true
        )
        try await Task.detached {
            try Self.withSource(url: url, directory: directory, startTime: 2) { source in
                #expect(source is ProgressiveDecoder)
                #expect(source.position == 88_200)
                expectTone(try #require(try source.read(maxFrames: 512)), at: 88_200)
            }
        }.value
        // The download from the start is cancelled for the one from two seconds; nothing is left open.
        #expect(RangeServer.requestedRanges(path) == ["bytes=0-", ""])
        #expect(RangeServer.cancellations(path) >= 1)
        #expect(await waitForReconnectEvent { RangeServer.openConnections(path) == 0 })
    }

    @Test func aStalledConnectionUnderAnAdoptedDownloadResumesWhereItStopped() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try Self.streamingFLAC(StreamDecoderTests.encodedTone(.flac))
        let path = "/Audio/ext-\(UUID().uuidString)/stream"
        // The first 64 KB arrive, then the connection goes quiet, as in a dead zone.
        let url = RangeServer.register(data, path: path, stallAfter: 64 * 1024)
        let clock = ReconnectTestClock()
        let cache = try StreamCache(
            url: url, directory: directory, configuration: RangeServer.configuration,
            reconnectPolicy: StreamReconnectPolicy(delays: [0.01, 0.02, 0.04], stallTimeout: 0.5),
            openingTimeout: 0.5, clock: clock.clock
        )
        defer { cache.cancel() }
        cache.start()
        let reading = Task.detached {
            let decoder = try ProgressiveDecoder(
                url: url, headers: [:], container: "flac", startTime: 0, configuration: RangeServer.configuration,
                timeout: 5, keepsDownload: true, directory: directory, adopting: cache
            )
            var frames = 0
            while let buffer = try decoder.read(maxFrames: 8192) { frames += Int(buffer.frameLength) }
            return frames
        }
        try #require(
            await waitForReconnectEvent { cache.downloadedCount == 64 * 1024 && clock.hasScheduled(after: 0.5) })
        clock.advance(by: 0.5)
        try #require(await waitForReconnectEvent { clock.hasScheduled(after: 0.01) })
        clock.advance(by: 0.01)

        // The download picks up where it stopped, and the decoder plays on to the song's end.
        #expect(Self.isWholeSong(try await reading.value))
        #expect(RangeServer.requestedRanges(path) == ["bytes=0-", "bytes=65536-"])
    }

    /// "Bad News" skipped straight to the next song: a FLAC written while streaming, once whole on
    /// the phone (song cache or downloads), declared a length of zero and so ended before playing.
    @Test func aFLACWithNoLengthInItsHeaderPlaysWholeFromTheFileOnThePhone() throws {
        let data = try Self.streamingFLAC(StreamDecoderTests.encodedTone(.flac))
        let file = try directory().appending(path: "cached.flac")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try data.write(to: file)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2))
        for startTime in [0.0, 2.0] {
            let feeder = EngineFeeder(
                stream: .file(url: file, headers: [:], container: "flac"), startTime: startTime, format: format,
                factory: PCMSourceFactory { _, startTime in
                    let decoder = try StreamDecoder(
                        source: FileBytes(file), typeHint: StreamDecoder.typeHint(forContainer: "flac"))
                    #expect(decoder.knownLengthInFrames == nil)
                    if startTime > 0 { try decoder.seek(to: AVAudioFramePosition(startTime * Self.sampleRate)) }
                    return decoder
                }, offline: true
            )
            defer { feeder.cancel() }
            feeder.request(through: AVAudioFramePosition(Self.frameCount) * 2)
            feeder.fillSynchronously()
            let snapshot = feeder.snapshot
            #expect(snapshot.failure == nil)
            #expect(snapshot.ended)
            #expect(
                snapshot.generated == AVAudioFramePosition(Self.frameCount)
                    - AVAudioFramePosition(startTime * Self.sampleRate))
            let first = try #require(feeder.takeReady().first)
            expectTone(first.buffer, at: AVAudioFramePosition(startTime * Self.sampleRate), gain: engineDeckGain)
        }
    }

    // MARK: Seeking into what's here

    /// A whole song on the phone, and a lyric tap forward took 15 seconds. Any request after
    /// the first one here never answers, so a seek that asked the server would never play.
    @Test(arguments: [false, true])
    func aSeekForwardIntoAFullyReceivedFLACPlaysAtOnceWithoutARequest(noLengthInHeader: Bool) async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let tone =
            noLengthInHeader
            ? try Self.streamingFLAC(StreamDecoderTests.encodedTone(.flac)) : try StreamDecoderTests.referenceFLAC()
        let path = "/Audio/ext-\(UUID().uuidString)/stream"
        let url = RangeServer.register(tone, path: path, leavesOpen: true, holdsLaterRequests: true)
        let track = PlayableTrack(
            id: StreamDiagnostics.songID(from: url), title: "Tone", artist: "Test",
            duration: Double(Self.frameCount) / Self.sampleRate, container: "flac"
        )
        let completion = CompletionRecorder()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2))
        let feeder = EngineFeeder(
            stream: .file(url: url, headers: [:], container: "flac"), startTime: 0, format: format,
            factory: PCMSourceFactory { stream, startTime in
                try StreamCache.withPlaybackContext(track: track) {
                    try StreamCache.withCompletion({ completion.record($0) }) {
                        try PCMSourceFactory.openNetworkSource(
                            stream, startTime: startTime, configuration: RangeServer.configuration, directory: directory
                        )
                    }
                }
            }, offline: false
        )
        defer { feeder.cancel() }
        feeder.request(through: 8192)
        #expect(await completion.first() == tone)
        try #require(await waitForReconnectEvent { feeder.loadedAudio?.isComplete == true })

        let target = 4.5
        let started = ContinuousClock.now
        feeder.seek(to: target)
        feeder.request(through: 8192)
        let ready = await waitForReconnectEvent { feeder.snapshot.generated >= 8192 || feeder.snapshot.failure != nil }
        let elapsed = started.duration(to: .now)
        try #require(ready, "the seek waited \(elapsed) for audio")
        #expect(feeder.snapshot.failure == nil)
        let first = try #require(feeder.takeReady().first)
        expectTone(first.buffer, at: AVAudioFramePosition(target * Self.sampleRate), gain: engineDeckGain)
        #expect(RangeServer.requestedRanges(path) == ["bytes=0-"])
    }

    /// A seek back while playback waits at the edge of a slow download cuts that read short; the
    /// reader opened for the seek takes the download over instead of asking the server again.
    @Test func aSeekBackWhileWaitingForTheDownloadPlaysWhatsHereWithoutARequest() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/\(UUID().uuidString)/stream"
        // About four seconds arrive, then the connection stalls; any other request never answers.
        let url = RangeServer.register(
            try StreamDecoderTests.referenceFLAC(), path: path, stallAfter: 128 * 1024, holdsLaterRequests: true
        )
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2))
        let feeder = EngineFeeder(
            stream: .file(url: url, headers: [:], container: "flac"), startTime: 0, format: format,
            factory: PCMSourceFactory { stream, startTime in
                try PCMSourceFactory.openNetworkSource(
                    stream, startTime: startTime, configuration: RangeServer.configuration, directory: directory
                )
            }, offline: false
        )
        defer { feeder.cancel() }
        feeder.request(through: AVAudioFramePosition(Self.frameCount))
        try #require(await waitForReconnectEvent { feeder.snapshot.generated >= 44_100 })
        // Decoding has used what arrived and waits for more.
        var generated = feeder.snapshot.generated
        while true {
            try await Task.sleep(for: .milliseconds(100))
            let now = feeder.snapshot.generated
            if now == generated { break }
            generated = now
        }

        let target = 0.25
        feeder.seek(to: target)
        feeder.request(through: 4096)
        let ready = await waitForReconnectEvent { feeder.snapshot.generated >= 4096 || feeder.snapshot.failure != nil }
        try #require(ready)
        #expect(feeder.snapshot.failure == nil)
        let first = try #require(feeder.takeReady().first)
        expectTone(first.buffer, at: AVAudioFramePosition(target * Self.sampleRate), gain: engineDeckGain)
        // Nothing opens the song again or asks for the seek; at most the stalled download resumes.
        let requests = RangeServer.requestedRanges(path)
        #expect(requests.first == "bytes=0-")
        #expect(requests.dropFirst().allSatisfy { $0 == "bytes=\(128 * 1024)-" }, "\(requests)")
        #expect(RangeServer.openConnections(path) == 1)
    }

    // MARK: The end of a song

    /// A song sat at 3:05 of 3:05: its connection stayed open after the last byte. Whichever way the
    /// song plays, its decoder reports the end, which is what moves the player on to the next song.
    @Test(arguments: [false, true])
    func aSongWhoseConnectionStaysOpenStillEnds(noLengthInHeader: Bool) async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let tone =
            noLengthInHeader
            ? try Self.streamingFLAC(StreamDecoderTests.encodedTone(.flac)) : try StreamDecoderTests.referenceFLAC()
        let path = "/Audio/ext-\(UUID().uuidString)/stream"
        let url = RangeServer.register(tone, path: path, leavesOpen: true)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2))
        let feeder = EngineFeeder(
            stream: .file(url: url, headers: [:], container: "flac"), startTime: 0, format: format,
            factory: PCMSourceFactory { stream, startTime in
                try PCMSourceFactory.openNetworkSource(
                    stream, startTime: startTime, configuration: RangeServer.configuration, directory: directory
                )
            }, offline: false
        )
        defer { feeder.cancel() }
        feeder.request(through: AVAudioFramePosition(Self.frameCount) * 2)
        try #require(await waitForReconnectEvent { feeder.snapshot.ended || feeder.snapshot.failure != nil })
        #expect(feeder.snapshot.failure == nil)
        #expect(Self.isWholeSong(Int(feeder.snapshot.generated)))
        #expect(RangeServer.requestedRanges(path) == ["bytes=0-"])
        #expect(await waitForReconnectEvent { RangeServer.openConnections(path) == 0 })
    }

    // MARK: Copies on this iPhone

    /// "Bad News" ended at once every time it played from a broken copy on the phone. A copy that
    /// comes back empty gives itself up and the song streams instead, without showing an error.
    @Test @MainActor func anEmptyCopyOnThePhoneIsThrownAwayAndTheSongStreams() async throws {
        let resolver = CopyThenStreamResolver()
        let player = AudioPlayer(
            resolver: resolver, settings: Self.settings(),
            sources: engineTestSources([
                "empty-copy": .init(frames: 1_000, signal: .constant(0.2)),
                "streamed": .init(frames: AVAudioFramePosition(Self.sampleRate * 6), signal: .constant(0.3)),
            ]),
            rendering: .offline(sampleRate: Self.sampleRate)
        )
        defer { player.stop() }
        var errors: [String] = []
        var advances: [String] = []
        player.onError = { track, _ in errors.append(track.id) }
        player.onAdvance = { advances.append($0.id) }
        let song = PlayableTrack(id: "song", title: "Song", artist: "Test", duration: 6)
        player.load(song, next: nil)
        try await player.prepareForRendering()

        // The copy ends almost at once, so the player gives it up and resolves the song again.
        var rendered: [Float] = []
        for _ in 0..<8 {
            do {
                let buffer = try player.render(frames: 1024)
                rendered.append(
                    contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            } catch AudioEngineFailure.sourceNotReady {
                try await player.prepareForRendering()
            }
        }
        #expect(resolver.discarded == ["song"])
        #expect(errors.isEmpty)
        #expect(advances.isEmpty)
        #expect(player.currentTrack?.id == "song")
        #expect(rendered.suffix(1024).allSatisfy { abs($0 - 0.3) < 1e-6 })
    }

    // MARK: Another source for the playing song

    /// The service the listener chose took fifteen seconds to answer, and the song was silent for all of them. It plays
    /// on from the source it has, and goes over at the same place in the song once the new one has audio.
    @Test @MainActor func aSongPlaysOnUntilTheChosenSourceIsReady() async throws {
        let (player, resolver) = Self.playerWithTwoSources(second: .init(frames: Self.minute, signal: .ramp))
        defer { player.stop() }
        try await player.prepareForRendering()
        let step = 1_024
        var rendered = try Self.render(player, frames: 40 * step)
        player.openAgain(trackID: "song")
        rendered += try Self.render(player, frames: 40 * step)
        #expect(player.status == .playing)
        #expect(player.isChangingSource)
        #expect(player.sourceChange == .opening)
        resolver.gate.open()
        try await player.prepareForRendering()
        rendered += try Self.render(player, frames: 40 * step)
        #expect(!player.isChangingSource)
        #expect(player.sourceChange == .changed)
        #expect(resolver.settled == [true])

        #expect(resolver.discarded == ["song"])
        // Both sources hold the same song, whose samples count up: no gap, no repeat and no jump.
        for index in rendered.indices {
            let expected = Float(Double(index) / 1_000_000)
            guard abs(rendered[index] - expected) > 1e-5 else { continue }
            Issue.record("sample \(index) is \(rendered[index]), not \(expected)")
            return
        }
        #expect(resolver.opened.last == "second")
    }

    @Test @MainActor func aChosenSourceThatFailsLeavesTheSongPlaying() async throws {
        let (player, resolver) = Self.playerWithTwoSources(
            second: .init(frames: Self.minute, signal: .constant(0.9), failsToOpen: true))
        defer { player.stop() }
        var errors: [String] = []
        player.onError = { track, _ in errors.append(track.id) }
        try await player.prepareForRendering()
        _ = try Self.render(player, frames: 4_096)
        player.openAgain(trackID: "song")
        resolver.gate.open()
        try await player.prepareForRendering()
        let rendered = try Self.render(player, frames: 8_192)

        #expect(errors.isEmpty)
        #expect(player.status == .playing)
        #expect(!player.isChangingSource)
        #expect(player.sourceChange == .failed)
        #expect(resolver.settled == [false])
        #expect(abs(rendered[8_191] - Float(Double(4_096 + 8_191) / 1_000_000)) < 1e-5)
    }

    /// A song goes on after a stretch of its file that can't be read, and the source on its way stays on its way.
    @Test @MainActor func aSkippedDamagedStretchKeepsTheOpeningSource() async throws {
        let damage = AVAudioFramePosition(10_000)..<AVAudioFramePosition(Self.sampleRate * 5)
        let (player, resolver) = Self.playerWithTwoSources(
            first: .init(frames: Self.minute, signal: .constant(0.4), unreadable: damage),
            second: .init(frames: Self.minute, signal: .constant(0.9)))
        defer { player.stop() }
        try await player.prepareForRendering()
        _ = try Self.render(player, frames: 4_096)
        player.openAgain(trackID: "song")
        _ = try Self.render(player, frames: 8_192)
        let own = try Self.render(player, frames: 4_096)
        #expect(player.position > 5)
        #expect(abs(own[4_095] - 0.4) < 1e-5)
        #expect(player.isChangingSource)
        #expect(resolver.settled.isEmpty)

        resolver.gate.open()
        try await player.prepareForRendering()
        let rendered = try Self.render(player, frames: 4_096)
        #expect(abs(rendered[4_095] - 0.9) < 1e-5)
        #expect(resolver.settled == [true])
    }

    @Test @MainActor func aSeekTakesTheOpeningSourceAlong() async throws {
        let (player, resolver) = Self.playerWithTwoSources(second: .init(frames: Self.minute, signal: .constant(0.9)))
        defer { player.stop() }
        try await player.prepareForRendering()
        _ = try Self.render(player, frames: 4_096)
        player.openAgain(trackID: "song")
        player.seek(to: 20)
        resolver.gate.open()
        try await player.prepareForRendering()
        let rendered = try Self.render(player, frames: 8_192)

        #expect(abs(rendered[8_191] - 0.9) < 1e-5)
        #expect(abs(player.position - (20 + 8_192 / Self.sampleRate)) < 0.01)
    }

    @Test @MainActor func theNextSongEndsTheWaitForAChosenSource() async throws {
        let (player, resolver) = Self.playerWithTwoSources(second: .init(frames: Self.minute, signal: .constant(0.9)))
        defer { player.stop() }
        try await player.prepareForRendering()
        _ = try Self.render(player, frames: 4_096)
        player.openAgain(trackID: "song")
        player.load(PlayableTrack(id: "other", title: "Other", artist: "Test", duration: 60), next: nil)
        resolver.gate.open()
        try await player.prepareForRendering()
        let rendered = try Self.render(player, frames: 4_096)

        #expect(player.currentTrack?.id == "other")
        #expect(player.sourceChange == nil)
        #expect(resolver.settled == [false])
        #expect(abs(rendered[4_095] - 0.3) < 1e-5)
    }

    /// A server that tries the chosen service first and then others needs longer than a song that is waited for may take,
    /// and the stream gave up after fifteen seconds of the minute the player waits. Once the song has gone over to it,
    /// the ordinary time counts again.
    @Test @MainActor func aSourceThatOpensWhileTheSongPlaysHasAMinute() async throws {
        let limit: @Sendable (StreamPlaybackContext) -> TimeInterval = {
            $0.standIn?.startupTimeout(insteadOf: $0.startupTimeout) ?? $0.startupTimeout
        }
        let opened = Mutex<[(name: String, limit: TimeInterval, context: StreamPlaybackContext)]>([])
        let (player, resolver) = Self.playerWithTwoSources(
            second: .init(frames: Self.minute, signal: .ramp),
            opening: { name in
                guard let context = StreamCache.currentPlaybackContext else { return }
                opened.withLock { $0.append((name, limit(context), context)) }
            })
        defer { player.stop() }
        resolver.gate.open()
        try await player.prepareForRendering()
        _ = try Self.render(player, frames: 4_096)
        player.openAgain(trackID: "song")
        try await player.prepareForRendering()
        _ = try Self.render(player, frames: 4_096)

        #expect(player.sourceChange == .changed)
        #expect(opened.withLock { $0.map(\.name) } == ["first", "second"])
        #expect(opened.withLock { $0.map(\.limit) } == [15, 60])
        #expect(opened.withLock { $0.map { limit($0.context) } } == [15, 15])
    }

    /// With the microphone on the song plays on without its vocals, and goes over once the stems of the new source can
    /// follow at the same place. Both sources are of another loudness, so stems of the one over the other are heard.
    @Test @MainActor func aSongKeepsItsStemsUntilThoseOfTheChosenSourceAreReady() async throws {
        let split = EngineResolveGate()
        let separate: StemSeparation = { segment in
            let isChosen = segment.left.contains { $0 > 0.5 * engineDeckGain }
            if isChosen { await split.wait() }
            return try await stemStreamIdentity(segment)
        }
        let (player, resolver) = Self.playerWithTwoSources(
            first: .init(frames: Self.minute, signal: .constant(0.4)),
            second: .init(frames: Self.minute, signal: .constant(0.9)), separate: separate)
        defer { player.stop() }
        player.karaoke = KaraokeSettings(vocals: 0)
        try await player.prepareKaraokeForRendering()
        _ = try Self.render(player, frames: 8_192)
        player.openAgain(trackID: "song")
        var rendered = try Self.render(player, frames: 8_192)
        #expect(player.sourceChange == .opening && player.status == .playing)

        resolver.gate.open()
        try await player.prepareForRendering()
        rendered += try Self.render(player, frames: 8_192)
        #expect(player.sourceChange == .opening && player.status == .playing)

        split.open()
        try await player.prepareKaraokeForRendering()
        #expect(player.sourceChange == .changed)
        rendered += try Self.render(player, frames: 4 * Int(Self.sampleRate))
        #expect(rendered.allSatisfy { abs($0) < 1e-3 })
        #expect(abs(player.position - Double(8_192 + rendered.count) / Self.sampleRate) < 0.01)

        // Stems kept for a jump are the new source's as well.
        player.seek(to: 1)
        try await player.prepareKaraokeForRendering()
        #expect(try Self.render(player, frames: 8_192).allSatisfy { abs($0) < 1e-3 })
        player.karaoke = KaraokeSettings(vocals: 1)
        #expect(try abs(Self.render(player, frames: 8_192)[8_191] - 0.9) < 1e-3)
        #expect(resolver.settled == [true])
    }

    @Test @MainActor func aSongKeepsItsStemsWhenTheChosenSourceFails() async throws {
        let (player, resolver) = Self.playerWithTwoSources(
            first: .init(frames: Self.minute, signal: .constant(0.4)),
            second: .init(frames: Self.minute, signal: .constant(0.9), failsToOpen: true),
            separate: stemStreamIdentity)
        defer { player.stop() }
        player.karaoke = KaraokeSettings(vocals: 0)
        try await player.prepareKaraokeForRendering()
        _ = try Self.render(player, frames: 8_192)
        player.openAgain(trackID: "song")
        var rendered = try Self.render(player, frames: 8_192)
        resolver.gate.open()
        try await player.prepareKaraokeForRendering()
        rendered += try Self.render(player, frames: 4 * Int(Self.sampleRate))

        #expect(player.sourceChange == .failed && player.status == .playing)
        #expect(resolver.settled == [false])
        #expect(rendered.allSatisfy { abs($0) < 1e-3 })
        player.karaoke = KaraokeSettings(vocals: 1)
        #expect(try abs(Self.render(player, frames: 8_192)[8_191] - 0.4) < 1e-3)
    }

    /// The microphone is tapped while the source opens: the song that plays joins or leaves karaoke at once, and the new
    /// source goes on the same way.
    @Test(arguments: [true, false])
    @MainActor func karaokeCanBeTurnedOnOrOffWhileASourceOpens(turnsOn: Bool) async throws {
        let (player, resolver) = Self.playerWithTwoSources(
            first: .init(frames: Self.minute, signal: .constant(0.4)),
            second: .init(frames: Self.minute, signal: .constant(0.9)), separate: stemStreamIdentity)
        defer { player.stop() }
        if !turnsOn { player.karaoke = KaraokeSettings(vocals: 0) }
        try await player.prepareKaraokeForRendering()
        _ = try Self.render(player, frames: 8_192)
        player.openAgain(trackID: "song")
        player.karaoke = turnsOn ? KaraokeSettings(vocals: 0) : nil
        await player.karaokePlayback.settle()
        _ = try Self.render(player, frames: 16_384)
        let before = try Self.render(player, frames: 8_192)
        #expect(player.sourceChange == .opening && player.status == .playing)
        #expect(before.allSatisfy { abs($0 - (turnsOn ? 0 : 0.4)) < 1e-3 })

        resolver.gate.open()
        try await player.prepareKaraokeForRendering()
        let after = try Self.render(player, frames: 4 * Int(Self.sampleRate))
        #expect(player.sourceChange == .changed && player.status == .playing)
        #expect(after.allSatisfy { abs($0 - (turnsOn ? 0 : 0.9)) < 1e-3 })
        #expect(resolver.settled == [true])
    }

    private static var minute: AVAudioFramePosition { AVAudioFramePosition(sampleRate * 60) }

    @MainActor private static func playerWithTwoSources(
        first: EngineTestSourceSpec = .init(frames: minute, signal: .ramp), second: EngineTestSourceSpec,
        separate: StemSeparation? = nil, opening: @escaping @Sendable (String) -> Void = { _ in }
    ) -> (AudioPlayer, TwoSourcesResolver) {
        let resolver = TwoSourcesResolver()
        let sources = engineTestSources([
            "first": first, "second": second, "other": .init(frames: minute, signal: .constant(0.3)),
        ])
        let player = AudioPlayer(
            resolver: resolver, settings: settings(),
            sources: PCMSourceFactory { source, startTime in
                if case .file(let url, _, _) = source { opening(url.lastPathComponent) }
                return try sources.open(source, startTime)
            },
            rendering: .offline(sampleRate: sampleRate)
        )
        if let separate { player.useKaraokeSeparator(separate) }
        player.load(PlayableTrack(id: "song", title: "Song", artist: "Test", duration: 60), next: nil)
        return (player, resolver)
    }

    @MainActor private static func render(_ player: AudioPlayer, frames: Int) throws -> [Float] {
        var rendered: [Float] = []
        while rendered.count < frames {
            let buffer = try player.render(frames: AVAudioFrameCount(min(1_024, frames - rendered.count)))
            let samples = try #require(buffer.floatChannelData)
            rendered.append(contentsOf: UnsafeBufferPointer(start: samples[0], count: Int(buffer.frameLength)))
        }
        return rendered
    }

    // MARK: Helpers

    /// A FLAC decoded as it streams, with no length to trim it by, ends within its last block.
    private static func isWholeSong(_ frames: Int) -> Bool {
        frames > frameCount - 4096 && frames <= frameCount
    }

    private static func settings() -> PlaybackSettings {
        var result = PlaybackSettings()
        result.crossfadeSeconds = 0
        result.normalization = .off
        return result
    }

    private static func withSource<Value>(
        url: URL, directory: URL, startTime: TimeInterval = 0, completion: CompletionRecorder? = nil,
        operation: (any PCMSource) throws -> Value
    ) throws -> Value {
        let cancellation = EngineCancellation()
        // Ends a read a regression leaves waiting on a connection that never closes.
        let deadline = Task.detached {
            try await Task.sleep(for: .seconds(20))
            cancellation.cancel()
        }
        defer {
            deadline.cancel()
            cancellation.cancel()
        }
        let track = PlayableTrack(
            id: StreamDiagnostics.songID(from: url), title: "Tone", artist: "Test",
            duration: Double(frameCount) / sampleRate, container: "flac"
        )
        return try cancellation.withCurrent {
            try StreamCache.withPlaybackContext(track: track) {
                let open = {
                    try PCMSourceFactory.openNetworkSource(
                        .file(url: url, headers: [:], container: "flac"), startTime: startTime,
                        configuration: RangeServer.configuration, directory: directory
                    )
                }
                let source =
                    try completion.map { recorder in
                        try StreamCache.withCompletion({ recorder.record($0) }, operation: open)
                    } ?? open()
                return try operation(source)
            }
        }
    }

    /// A FLAC as written while streaming: STREAMINFO keeps the format but gives no length or checksum.
    static func streamingFLAC(_ data: Data) throws -> Data {
        var bytes = [UInt8](data)
        try #require(bytes.starts(with: Array("fLaC".utf8)))
        try #require(bytes[4] & 0x7f == 0 && Array(bytes[5..<8]) == [0, 0, 34])
        bytes[21] &= 0xf0
        for index in 22..<42 { bytes[index] = 0 }
        return Data(bytes)
    }

    private func read(_ cache: StreamCache, at offset: Int, count: Int) async throws -> Data {
        try await Task.detached {
            var bytes = [UInt8](repeating: 0, count: count)
            let read = try bytes.withUnsafeMutableBytes {
                try cache.read(into: $0.baseAddress!, offset: Int64(offset), count: $0.count)
            }
            return Data(bytes.prefix(read))
        }.value
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Stream connections \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// A file on the phone, as the song cache and downloads read it.
private final class FileBytes: ByteSource {
    private let data: Data

    init(_ url: URL) throws { data = try Data(contentsOf: url) }

    func length() throws -> Int64 { Int64(data.count) }

    func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int {
        guard offset >= 0, offset < Int64(data.count), count > 0 else { return 0 }
        let count = min(count, data.count - Int(offset))
        data.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!.advanced(by: Int(offset)), byteCount: count) }
        return count
    }
}

/// Plays a song from a broken copy on the phone until it's thrown away, then from the stream.
private final class CopyThenStreamResolver: StreamResolving, LocalCopyDiscarding {
    private let state = Mutex<[String]>([])

    var discarded: [String] { state.withLock { $0 } }

    func playsLocalCopy(of track: PlayableTrack) -> Bool { !state.withLock { $0.contains(track.id) } }

    func source(for track: PlayableTrack) async throws -> StreamSource {
        let name = state.withLock { $0.contains(track.id) } ? "streamed" : "empty-copy"
        return .file(url: URL(filePath: "/engine-tests/\(name)"), headers: [:], container: "pcm")
    }

    func discardLocalCopy(of track: PlayableTrack) async {
        state.withLock { $0.append(track.id) }
    }
}

/// Plays a song from one source until its copy is thrown away, then from another that takes its time to answer.
private final class TwoSourcesResolver: StreamResolving, LocalCopyDiscarding {
    let gate = EngineResolveGate()
    private let state = Mutex<(discarded: [String], opened: [String], settled: [Bool])>(([], [], []))

    var discarded: [String] { state.withLock { $0.discarded } }
    var opened: [String] { state.withLock { $0.opened } }
    /// Whether the song went on from the chosen source, each time one was settled.
    var settled: [Bool] { state.withLock { $0.settled } }

    func playsLocalCopy(of track: PlayableTrack) -> Bool { false }

    func chosenSourceSettled(for track: PlayableTrack, isTaken: Bool) {
        state.withLock { $0.settled.append(isTaken) }
    }

    func source(for track: PlayableTrack) async throws -> StreamSource {
        let name = track.id != "song" ? "other" : discarded.contains(track.id) ? "second" : "first"
        if name == "second" { await gate.wait() }
        state.withLock { $0.opened.append(name) }
        return .file(url: URL(filePath: "/engine-tests/\(name)"), headers: [:], container: "pcm")
    }

    func discardLocalCopy(of track: PlayableTrack) async {
        state.withLock { $0.discarded.append(track.id) }
    }
}

private func expectTone(
    _ buffer: AVAudioPCMBuffer, at frame: AVAudioFramePosition, gain: Float = 1, tolerance: Float = 1e-3
) {
    for channel in 0..<2 {
        let worst =
            (0..<min(64, Int(buffer.frameLength))).map {
                abs(
                    buffer.floatChannelData![channel][$0] - StreamDecoderTests.tone(
                        frame: Int(frame) + $0, channel: channel) * gain)
            }.max() ?? 1
        #expect(worst < tolerance * gain, "channel \(channel) does not start at frame \(frame): \(worst)")
    }
}
