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

    /// A song that has downloaded to its end needs no server for a conversion that fails in its middle.
    @Test func aFailedConversionInALoadedSongIsRepeatedWithoutTheServer() async throws {
        let reference = try Self.samples(of: Self.open(conversion: .live, timeout: 20))
        let (decoder, path) = try await Self.loadedSong(failing: { $0 == 4 })
        let audio = try await Task.detached { try Self.samples(of: decoder) }.value

        #expect(audio.count == reference.count)
        let worst = zip(audio, reference).map { abs($0 - $1) }.max() ?? 1
        #expect(worst < 0.001)
        #expect(ChunkedServer.requests(path).isEmpty)
    }

    /// Where converters keep failing, a short stretch is silent and the rest of the song keeps its place.
    @Test func aShortStretchNoConverterReadsIsSilence() async throws {
        let reference = try Self.samples(of: Self.open(conversion: .live, timeout: 20))
        let (decoder, path) = try await Self.loadedSong(failing: { (4...6).contains($0) })
        let audio = try await Task.detached { try Self.samples(of: decoder) }.value

        #expect(audio.count == reference.count)
        let wrong = zip(audio, reference).enumerated().filter { abs($0.element.0 - $0.element.1) > 0.001 }
        #expect((8_000...8_192).contains(wrong.count))
        #expect(wrong.allSatisfy { $0.element.0 == 0 })
        #expect((wrong.last?.offset ?? 0) - (wrong.first?.offset ?? 0) < 8_192)
        #expect(ChunkedServer.requests(path).isEmpty)
    }

    @Test func aLongStretchNoConverterReadsIsReportedWithWhereTheAudioGoesOn() async throws {
        let reference = try Self.samples(of: Self.open(conversion: .live, timeout: 20))
        let (decoder, path) = try await Self.loadedSong(failing: { (4...16).contains($0) })
        let (before, gap, after) = try await Task.detached {
            var before: [Float] = []
            var gap: UnreadableAudio?
            do {
                while let buffer = try decoder.read(maxFrames: 8192) { before += Self.samples(in: buffer) }
            } catch { gap = error as? UnreadableAudio }
            let hole = try #require(gap)
            try decoder.seek(to: AVAudioFramePosition((hole.end * 44_100).rounded()))
            return (before, hole, try Self.samples(of: decoder))
        }.value

        #expect(before.count == Int((gap.start * 44_100).rounded()))
        #expect(gap.end - gap.start > 1 && gap.end - gap.start < 3)
        #expect(zip(before, reference).allSatisfy { abs($0 - $1) < 0.001 })
        let rest = reference.dropFirst(Int((gap.end * 44_100).rounded()))
        #expect(after.count == rest.count)
        #expect(zip(after, rest).allSatisfy { abs($0 - $1) < 0.001 })
        #expect(ChunkedServer.requests(path).isEmpty)
    }

    @Test func conversionsThatFailInTheLastSecondEndTheSong() async throws {
        let reference = try Self.samples(of: Self.open(conversion: .live, timeout: 20))
        let (decoder, path) = try await Self.loadedSong(failing: { $0 >= 30 })
        let audio = try await Task.detached { try Self.samples(of: decoder) }.value

        #expect(audio.count < reference.count && audio.count > reference.count - 44_100)
        #expect(zip(audio, reference).allSatisfy { abs($0 - $1) < 0.001 })
        #expect(ChunkedServer.requests(path).isEmpty)
    }

    /// Core Audio gives an error for an AAC frame without its content, and the converter that met it then works no more.
    @Test func damagedPacketsOfALoadedSongCostAMomentOfIt() async throws {
        let sound = try Self.aac()
        let reference = try await Task.detached {
            try Self.samples(of: Self.open(data: sound, container: "aac", conversion: .live, timeout: 20))
        }.value
        var damaged = sound
        for frame in Self.adtsFrames(of: sound)[120..<126] {
            for index in frame.dropFirst(7) { damaged[index] = 0 }
        }
        let errors = Mutex(0)
        let conversion = ProgressiveConversion { converter, output, input in
            let result = ProgressiveConversion.live.convert(converter, output, input)
            if result.status == .error { errors.withLock { $0 += 1 } }
            return result
        }
        let path = "/Audio/\(UUID().uuidString)/stream.aac"
        let decoder = try Self.open(
            data: damaged, path: path, container: "aac", conversion: conversion, timeout: 5, keepsDownload: true)
        let audio = try await Task.detached { try Self.samples(of: decoder) }.value

        #expect(errors.withLock { $0 } > 1)
        #expect(audio.count == reference.count)
        let wrong = zip(audio, reference).enumerated().filter { abs($0.element.0 - $0.element.1) > 0.01 }.map(\.offset)
        #expect(wrong.count > 5 * 1_024)
        #expect((wrong.last ?? 0) - (wrong.first ?? 0) < 22_050)
        #expect(ChunkedServer.requests(path).count == 1)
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

    /// Six seconds of a tone as an AAC stream.
    private static func aac() throws -> Data {
        let url = FileManager.default.temporaryDirectory.appending(path: "Conversion \(UUID().uuidString).aac")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let tone = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 6))
        tone.frameLength = tone.frameCapacity
        for channel in 0..<2 {
            for frame in 0..<Int(tone.frameLength) {
                tone.floatChannelData?[channel][frame] = StreamDecoderTests.tone(frame: frame, channel: channel)
            }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000,
        ]
        // The file is finished when it's released.
        try { try AVAudioFile(forWriting: url, settings: settings).write(from: tone) }()
        return try Data(contentsOf: url)
    }

    /// The byte ranges of an AAC stream's frames. Each begins with 7 bytes that say how long it is.
    private static func adtsFrames(of data: Data) -> [Range<Int>] {
        var frames: [Range<Int>] = []
        var start = 0
        while start + 7 <= data.count, data[start] == 0xFF {
            let length = Int(data[start + 3] & 3) << 11 | Int(data[start + 4]) << 3 | Int(data[start + 5]) >> 5
            guard length > 7, start + length <= data.count else { break }
            frames.append(start..<start + length)
            start += length
        }
        return frames
    }

    private static func samples(of decoder: ProgressiveDecoder) throws -> [Float] {
        var samples: [Float] = []
        while let buffer = try decoder.read(maxFrames: 8192) { samples += Self.samples(in: buffer) }
        return samples
    }

    private static func samples(in buffer: AVAudioPCMBuffer) -> [Float] {
        Array(UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength)))
    }

    /// Plays a kept download to its end.
    @concurrent private static func play(
        _ conversion: ProgressiveConversion, timeout: TimeInterval = 0.25
    ) async throws -> [Float] {
        try samples(
            of: open(conversion: conversion, timeout: timeout, clock: ReconnectTestClock.frozen, keepsDownload: true))
    }

    /// A song downloaded to its end, whose server has nothing for it any more. `failing` says which conversions,
    /// counted from 1, give an error; none of them runs before the server is gone.
    private static func loadedSong(
        failing: @escaping @Sendable (Int) -> Bool
    ) async throws -> (decoder: ProgressiveDecoder, path: String) {
        let calls = Mutex(0)
        let isCutOff = DispatchSemaphore(value: 0)
        let conversion = ProgressiveConversion { converter, output, input in
            let call = calls.withLock {
                $0 += 1
                return $0
            }
            if call == 2 { isCutOff.wait() }
            guard failing(call) else { return ProgressiveConversion.live.convert(converter, output, input) }
            return ProgressiveConversion.Result(status: .error, error: NSError(domain: "Test", code: 1))
        }
        defer { isCutOff.signal() }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let decoder = try open(path: path, conversion: conversion, timeout: 5, keepsDownload: true)
        let loaded = await waitForReconnectEvent { decoder.loadedAudio?.isComplete == true }
        try #require(loaded)
        // Registering the address anew also forgets the requests so far.
        _ = ChunkedServer.register(Data(), path: path, statusCode: 503)
        return (decoder, path)
    }

    private static func open(
        data: Data? = nil, path: String = "/Audio/\(UUID().uuidString)/stream.mp3", container: String = "mp3",
        conversion: ProgressiveConversion, timeout: TimeInterval, clock: StreamClock = .live,
        keepsDownload: Bool = false
    ) throws -> ProgressiveDecoder {
        let url = ChunkedServer.register(try data ?? ProgressiveDecoderTests.fixture(), path: path)
        return try ProgressiveDecoder(
            url: url, headers: [:], container: container, startTime: 0,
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
