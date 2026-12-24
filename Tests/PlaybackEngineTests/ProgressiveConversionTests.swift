import AVFAudio
import Foundation
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.patientLimit)
struct ProgressiveConversionTests {
    @Test func openingCanTimeOutWhileConversionIsStillBlocked() async throws {
        let gate = ConversionGate { _ in true }
        defer { gate.resume() }
        let finished = Mutex(false)
        let opening = Task.detached {
            defer { finished.withLock { $0 = true } }
            do {
                let decoder = try Self.open(conversion: gate.conversion, timeout: 0.1)
                withExtendedLifetime(decoder) {}
                return Optional<ProgressiveDecoder.Failure>.none
            } catch { return error as? ProgressiveDecoder.Failure }
        }
        let blocked = await waitForReconnectEvent { gate.isBlocked }
        #expect(blocked)
        let endedBeforeConversion = await waitForReconnectEvent { finished.withLock { $0 } }
        gate.resume()
        let failure = await opening.value
        #expect(endedBeforeConversion)
        #expect(failure == .timedOut || failure == .decode("Audio conversion timed out"))
    }

    @Test func aReaderTimesOutWithoutWaitingForABlockedConverterToReturn() async throws {
        let gate = ConversionGate { $0 >= 2 }
        defer { gate.resume() }
        let opened = Mutex(false)
        let opening = Task.detached {
            let decoder = try Self.open(conversion: gate.conversion, timeout: 0.25, clock: ReconnectTestClock.frozen)
            opened.withLock { $0 = true }
            return decoder
        }
        let ready = await waitForReconnectEvent { opened.withLock { $0 } }
        guard ready else {
            gate.resume()
            _ = try? await opening.value
            Issue.record("Opening must leave the stream lock available during the next conversion")
            return
        }
        let decoder = try await opening.value
        let blocked = await waitForReconnectEvent { gate.isBlocked }
        #expect(blocked)
        let finished = Mutex(false)
        let reading = Task.detached {
            defer { finished.withLock { $0 = true } }
            do {
                while try decoder.read(maxFrames: 32_768) != nil {}
                return Optional<ProgressiveDecoder.Failure>.none
            } catch { return error as? ProgressiveDecoder.Failure }
        }
        let endedBeforeConversion = await waitForReconnectEvent { finished.withLock { $0 } }
        gate.resume()
        let failure = await reading.value
        #expect(endedBeforeConversion)
        #expect(failure == .decode("Audio conversion timed out"))
    }

    /// Core Audio's converter can spin for good. The song goes on with another one, without a gap or a new request.
    @Test(arguments: [[1], [2], [6], [2, 3], [4, 9]])
    func aStuckConverterIsLeftBehindAndTheSongPlaysOn(stuck: [Int]) async throws {
        let reference = try Self.samples(of: Self.open(conversion: .live, timeout: 20))
        let gate = ConversionGate { stuck.contains($0) }
        defer { gate.resume() }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let audio = try await Task.detached {
            try Self.samples(
                of: Self.open(
                    path: path, conversion: gate.conversion, timeout: 0.25, clock: ReconnectTestClock.frozen,
                    keepsDownload: true))
        }.value

        #expect(gate.blockedCalls == stuck.count)
        #expect(audio.count == reference.count)
        let worst = zip(audio, reference).map { abs($0 - $1) }.max() ?? 1
        #expect(worst < 0.001)
        #expect(ChunkedServer.requests(path).count == 1)
    }

    /// The limit is the whole app's: a second song can't leave more converters behind than the first left room for.
    @Test func stuckConvertersAreLimitedOverAllSongs() async throws {
        let reference = try Self.samples(of: Self.open(conversion: .live, timeout: 20))
        let stuck = StuckConverters()
        let first = ConversionGate(stuck: stuck) { [2, 3].contains($0) }
        let second = ConversionGate(stuck: stuck) { $0 >= 2 }
        defer {
            first.resume()
            second.resume()
        }
        #expect(try await Self.play(first.conversion).count == reference.count)
        #expect(stuck.running == 2)

        // The second song fails after its conversion's time, and starts no other converter.
        await #expect(throws: ProgressiveDecoder.Failure.decode("Audio conversion timed out")) {
            try await Self.play(second.conversion)
        }
        #expect(second.blockedCalls == 1)
        #expect(stuck.running == 3)

        // Songs whose converter works play as ever.
        let working = ProgressiveConversion(stuck: stuck, convert: ProgressiveConversion.live.convert)
        #expect(try await Self.play(working).count == reference.count)

        // Converters that come back make room again.
        first.resume()
        second.resume()
        #expect(await waitForReconnectEvent { stuck.running == 0 })
        let third = ConversionGate(stuck: stuck) { $0 == 2 }
        defer { third.resume() }
        #expect(try await Self.play(third.conversion).count == reference.count)
        #expect(stuck.running == 1)
        #expect(stuck.total == 4)
    }

    @Test func aConverterStuckInAClosedSongCountsUntilItReturns() async throws {
        let gate = ConversionGate { $0 == 2 }
        defer { gate.resume() }
        try await Task.detached {
            let decoder = try Self.open(
                conversion: gate.conversion, timeout: 0.25, clock: ReconnectTestClock.frozen, keepsDownload: true)
            while !gate.isBlocked { try await Task.sleep(for: .milliseconds(1)) }
            withExtendedLifetime(decoder) {}
        }.value
        #expect(await waitForReconnectEvent { gate.stuck.running == 1 })
        gate.resume()
        #expect(await waitForReconnectEvent { gate.stuck.running == 0 })
        #expect(gate.stuck.total == 1)
    }

    /// Another song can take the last room while a conversion runs that began with the short deadline.
    @Test func aConversionThatCannotBeLeftBehindGetsItsWholeTime() async throws {
        let reference = try Self.samples(of: Self.open(conversion: .live, timeout: 20))
        let gate = ConversionGate { $0 == 2 }
        defer { gate.resume() }
        let playing = Task.detached { try await Self.play(gate.conversion, timeout: 20) }
        let blocked = await waitForReconnectEvent { gate.isBlocked }
        try #require(blocked)
        for _ in 0..<StuckConverters.limit { gate.stuck.add() }
        try await Task.sleep(for: .seconds(2.3))
        gate.resume()
        #expect(try await playing.value.count == reference.count)
        #expect(gate.stuck.total == StuckConverters.limit)
    }

    /// A song that has downloaded to its end isn't over when a conversion fails in its middle: the rest is fetched again.
    @Test func aFailedConversionInALoadedSongDoesNotEndIt() async throws {
        let reference = try Self.samples(of: Self.open(conversion: .live, timeout: 20))
        let calls = Mutex(0)
        let conversion = ProgressiveConversion { converter, output, input in
            let call = calls.withLock {
                $0 += 1
                return $0
            }
            guard call == 4 else { return ProgressiveConversion.live.convert(converter, output, input) }
            return ProgressiveConversion.Result(status: .error, error: NSError(domain: "Test", code: 1))
        }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let decoder = try Self.open(path: path, conversion: conversion, timeout: 5, keepsDownload: true)
        let loaded = await waitForReconnectEvent { decoder.loadedAudio?.isComplete == true }
        try #require(loaded)
        let audio = try await Task.detached { try Self.samples(of: decoder) }.value

        #expect(audio.count >= reference.count)
        // The first request after the song's own asks for the rest from where the audio ends.
        let requests = ChunkedServer.requests(path)
        #expect(requests.dropFirst().first?.url?.query()?.contains("startTimeTicks") == true)
    }

    @Test func aSeekDuringAStuckConversionPlaysFromWhereItWent() async throws {
        let gate = ConversionGate { $0 == 2 }
        defer { gate.resume() }
        let first = try await Task.detached {
            let decoder = try Self.open(
                conversion: gate.conversion, timeout: 0.25, clock: ReconnectTestClock.frozen, keepsDownload: true)
            while !gate.isBlocked { try await Task.sleep(for: .milliseconds(1)) }
            try decoder.seek(to: 110_250)
            let buffer = try #require(try decoder.read(maxFrames: 1024))
            return try withExtendedLifetime(buffer) { try #require(buffer.floatChannelData)[0][0] }
        }.value
        #expect(abs(first - StreamDecoderTests.tone(frame: 110_250, channel: 0)) < 0.05)
    }

    @Test func aConversionThatWasSuspendedWithTheAppHasNotRunOutOfTime() {
        let deadline = DispatchTime.now()
        #expect(ProgressiveStream.conversionCheck(deadline: deadline, now: deadline - 0.1) == .running)
        #expect(ProgressiveStream.conversionCheck(deadline: deadline, now: deadline + 0.1) == .expired)
        #expect(ProgressiveStream.conversionCheck(deadline: deadline, now: deadline + 60) == .held)
    }

    @Test func loadingAndCancellationCanFinishWhileConversionIsBlocked() async throws {
        let gate = ConversionGate { $0 == 2 }
        defer { gate.resume() }
        let cancellation = EngineCancellation()
        let opened = Mutex(false)
        let opening = Task.detached {
            let decoder = try cancellation.withCurrent {
                try Self.open(conversion: gate.conversion, timeout: 5, clock: ReconnectTestClock.frozen)
            }
            opened.withLock { $0 = true }
            return decoder
        }
        let ready = await waitForReconnectEvent { opened.withLock { $0 } }
        guard ready else {
            gate.resume()
            _ = try? await opening.value
            Issue.record("Opening must finish while the next conversion is blocked")
            return
        }
        let decoder = try await opening.value
        let blocked = await waitForReconnectEvent { gate.isBlocked }
        #expect(blocked)
        let finished = Mutex(false)
        let cancelling = Task.detached {
            _ = decoder.loadedAudio
            cancellation.cancel()
            finished.withLock { $0 = true }
        }
        let endedBeforeConversion = await waitForReconnectEvent { finished.withLock { $0 } }
        gate.resume()
        await cancelling.value
        #expect(endedBeforeConversion)
        #expect(throws: ProgressiveDecoder.Failure.cancelled) { try decoder.read() }
    }

    @Test func aSeekDuringOpeningKeepsTheCompletedDownload() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Opening transcode \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let audio = try ProgressiveDecoderTests.fixture()
        let url = ChunkedServer.register(audio, path: path)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let gate = ConversionGate { $0 == 1 }
        defer { gate.resume() }
        let completion = CompletionRecorder()
        let openings = Mutex(0)
        let feeder = EngineFeeder(
            stream: .transcode(url: url, headers: [:], container: "mp3"), startTime: 0, format: format,
            factory: PCMSourceFactory { _, startTime in
                openings.withLock { $0 += 1 }
                return try StreamCache.withCompletion({ completion.record($0) }) {
                    try ProgressiveDecoder(
                        url: url, headers: [:], container: "mp3", startTime: startTime,
                        configuration: ChunkedServer.configuration, timeout: 5,
                        keepsDownload: true, directory: directory, conversion: gate.conversion
                    )
                }
            }, offline: false
        )
        defer { feeder.cancel() }
        feeder.request(through: 8192)
        #expect(await completion.first() == audio)
        let blocked = await waitForReconnectEvent { gate.isBlocked }
        try #require(blocked)
        #expect(feeder.snapshot.generated == 0)

        // Completion can precede the first PCM, so the seek replaces an initializer still waiting for it.
        feeder.seek(to: 2.5)
        feeder.request(through: 8192)
        let reopened = await waitForReconnectEvent { openings.withLock { $0 == 2 } }
        gate.resume()
        try #require(reopened)
        let ready = await waitForReconnectEvent { feeder.snapshot.generated >= 8192 || feeder.snapshot.failure != nil }
        try #require(ready)
        #expect(feeder.snapshot.failure == nil)
        let first = try #require(feeder.takeReady().first)
        for channel in 0..<2 {
            let worst =
                (0..<min(64, Int(first.buffer.frameLength))).map {
                    abs(
                        first.buffer.floatChannelData![channel][$0]
                            - StreamDecoderTests.tone(frame: 110_250 + $0, channel: channel) * engineDeckGain)
                }.max() ?? 1
            #expect(worst < 0.05 * engineDeckGain)
        }
        #expect(ChunkedServer.requests(path).count == 1)
        #expect(feeder.loadedAudio?.isComplete == true)
        #expect(completion.count == 1)
    }

    @Test func cancellingAnOpeningClosesItsDownloadWhenTheDecodingThreadEnds() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "Cancelled transcode \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let audio = try ProgressiveDecoderTests.fixture()
        let url = ChunkedServer.register(audio, path: path)
        let gate = ConversionGate { $0 == 1 }
        defer { gate.resume() }
        let completion = CompletionRecorder()
        let cancellation = EngineCancellation()
        defer { cancellation.cancel() }
        let finished = Mutex(false)
        Thread {
            defer { finished.withLock { $0 = true } }
            do {
                let decoder = try cancellation.withCurrent {
                    try StreamCache.withCompletion({ completion.record($0) }) {
                        try ProgressiveDecoder(
                            url: url, headers: [:], container: "mp3", startTime: 0,
                            configuration: ChunkedServer.configuration, timeout: 5,
                            keepsDownload: true, directory: directory, conversion: gate.conversion
                        )
                    }
                }
                withExtendedLifetime(decoder) {}
                Issue.record("The interrupted opening must end as cancelled")
            } catch {
                #expect(error as? ProgressiveDecoder.Failure == .cancelled)
            }
        }.start()
        #expect(await completion.first() == audio)
        let blocked = await waitForReconnectEvent { gate.isBlocked }
        try #require(blocked)
        cancellation.cancel()
        let endedBeforeConversion = await waitForReconnectEvent { finished.withLock { $0 } }
        #expect(endedBeforeConversion)
        let closed = await waitForReconnectEvent {
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).isEmpty)
                == true
        }
        #expect(closed)
        #expect(ChunkedServer.requests(path).count == 1)
    }

    private static func samples(of decoder: ProgressiveDecoder) throws -> [Float] {
        var samples: [Float] = []
        while let buffer = try decoder.read(maxFrames: 8192) {
            guard let channel = buffer.floatChannelData?[0] else { break }
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        return samples
    }

    /// Plays a kept download to its end.
    @concurrent private static func play(
        _ conversion: ProgressiveConversion, timeout: TimeInterval = 0.25
    ) async throws -> [Float] {
        try samples(
            of: open(conversion: conversion, timeout: timeout, clock: ReconnectTestClock.frozen, keepsDownload: true))
    }

    private static func open(
        path: String = "/Audio/\(UUID().uuidString)/stream.mp3", conversion: ProgressiveConversion,
        timeout: TimeInterval, clock: StreamClock = .live, keepsDownload: Bool = false
    ) throws -> ProgressiveDecoder {
        let url = ChunkedServer.register(try ProgressiveDecoderTests.fixture(), path: path)
        return try ProgressiveDecoder(
            url: url, headers: [:], container: "mp3", startTime: 0,
            configuration: ChunkedServer.configuration, timeout: timeout,
            reconnectPolicy: StreamReconnectPolicy(delays: [0.01, 0.02, 0.04]), clock: clock,
            keepsDownload: keepsDownload, conversion: conversion
        )
    }
}

private final class ConversionGate: Sendable {
    private struct State {
        var calls = 0
        var blocked = 0
        var isOpen = false
    }

    private let state = Mutex(State())
    private let release = DispatchSemaphore(value: 0)
    private let blocks: @Sendable (Int) -> Bool
    let stuck: StuckConverters

    /// `blocks` says which calls, counted from 1, don't return until `resume`.
    init(stuck: StuckConverters = StuckConverters(), blocks: @escaping @Sendable (Int) -> Bool) {
        self.stuck = stuck
        self.blocks = blocks
    }

    var blockedCalls: Int { state.withLock { $0.blocked } }
    var isBlocked: Bool { blockedCalls > 0 }

    var conversion: ProgressiveConversion {
        ProgressiveConversion(stuck: stuck) { [self] converter, output, input in
            let shouldBlock = state.withLock {
                $0.calls += 1
                guard !$0.isOpen, blocks($0.calls) else { return false }
                $0.blocked += 1
                return true
            }
            if shouldBlock { release.wait() }
            return ProgressiveConversion.live.convert(converter, output, input)
        }
    }

    func resume() {
        let waiting = state.withLock {
            defer { $0.isOpen = true }
            return $0.isOpen ? 0 : $0.blocked
        }
        for _ in 0..<waiting { release.signal() }
    }
}
