import AVFAudio
import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.serialized, .patientLimit)
@MainActor
struct AudioPlayerTests {
    private static let sampleRate = 44_100.0
    private static let framesPerSecond = 44_100

    private func track(
        _ id: String, frames: Int, album: String? = nil, trackGain: Float? = nil, albumGain: Float? = nil
    ) -> PlayableTrack {
        PlayableTrack(
            id: id, title: id, artist: "Test artist", albumId: album,
            duration: Double(frames) / Self.sampleRate, trackGain: trackGain, albumGain: albumGain
        )
    }

    private func settings(crossfade: Double = 0) -> PlaybackSettings {
        var result = PlaybackSettings()
        result.crossfadeSeconds = crossfade
        result.normalization = .off
        return result
    }

    private func player(
        _ specifications: [String: EngineTestSourceSpec], settings: PlaybackSettings? = nil
    ) -> AudioPlayer {
        AudioPlayer(
            resolver: EngineTestResolver(), settings: settings ?? self.settings(),
            sources: engineTestSources(specifications), rendering: .offline(sampleRate: Self.sampleRate)
        )
    }

    private func render(
        _ player: AudioPlayer, frames: Int, sliceFrames: Int = 1_024,
        beforeSlice: (Int) -> Void = { _ in }
    ) throws -> [Float] {
        var result: [Float] = []
        result.reserveCapacity(frames)
        while result.count < frames {
            beforeSlice(result.count)
            let count = min(sliceFrames, frames - result.count)
            let buffer = try player.render(frames: AVAudioFrameCount(count))
            try #require(buffer.frameLength == AVAudioFrameCount(count))
            #expect(buffer.format.sampleRate == Self.sampleRate)
            try #require(buffer.format.channelCount == 2)
            let channels = try #require(buffer.floatChannelData)
            let length = Int(buffer.frameLength)
            var channelDifference: Float = 0
            for frame in 0..<length {
                channelDifference = max(channelDifference, abs(channels[0][frame] - channels[1][frame]))
            }
            #expect(channelDifference < 1e-6)
            result.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: length))
        }
        return result
    }

    private func peakError(_ samples: ArraySlice<Float>, from value: Float) -> Float {
        samples.reduce(0) { max($0, abs($1 - value)) }
    }

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        sqrt(samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count))
    }

    private func projectedAmplitude(_ samples: [Float], range: Range<Int>, frequency: Double) -> Double {
        var real = 0.0
        var imaginary = 0.0
        for index in range {
            let phase = 2 * .pi * frequency * Double(index) / Self.sampleRate
            real += Double(samples[index]) * cos(phase)
            imaginary += Double(samples[index]) * sin(phase)
        }
        return 2 * hypot(real, imaginary) / Double(range.count)
    }

    /// The audio kept ready grows with the song, so a held-up main thread doesn't silence it, and skipping stays cheap.
    @Test func theReserveGrowsAsASongPlays() {
        #expect(AudioPlayer.reserve(afterPlaying: 0) == 6)
        #expect(AudioPlayer.reserve(afterPlaying: 5) == 11)
        #expect(AudioPlayer.reserve(afterPlaying: 200) == 20)
    }

    /// Opened in the middle of a song, Now Playing's colors follow the audio that was queued before it opened too.
    @Test func levelsAreMeasuredAheadForAudioQueuedBeforeMeasuringBegan() async throws {
        let second = Self.framesPerSecond
        let player = player([
            "song": .init(frames: AVAudioFramePosition(30 * second), signal: .sine(frequency: 80, amplitude: 0.5))
        ])
        defer { player.stop() }
        player.load(track("song", frames: 30 * second), next: nil)
        try await player.prepareForRendering()
        _ = try render(player, frames: 2 * second)
        func isKnown(_ lead: TimeInterval) -> Bool {
            player.levelsAhead(at: player.timingAnchor.hostTime, lead: lead) != nil
        }
        #expect(!isKnown(0.5))

        player.measuresLevelsAhead = true
        _ = try render(player, frames: second / 2)
        #expect(isKnown(0.5))
        #expect(isKnown(5))
        #expect((player.levelsAhead(at: player.timingAnchor.hostTime, lead: 5)?.loudness ?? 0) > 0.1)
        #expect(!isKnown(25))
    }

    @Test func gaplessPlaybackPreservesEveryFrameAndFinishesOnce() async throws {
        let firstFrames = 50_000
        let secondFrames = 70_000
        let player = player([
            "first": .init(frames: AVAudioFramePosition(firstFrames), signal: .constant(0.5)),
            "second": .init(frames: AVAudioFramePosition(secondFrames), signal: .constant(0.5)),
        ])
        defer { player.stop() }
        var advances: [String] = []
        var finishes = 0
        player.onAdvance = { advances.append($0.id) }
        player.onFinished = { finishes += 1 }
        player.load(track("first", frames: firstFrames), next: track("second", frames: secondFrames))
        try await player.prepareForRendering()

        let total = firstFrames + secondFrames
        let samples = try render(player, frames: total + 4_096)
        #expect(samples.count == total + 4_096)
        #expect(peakError(samples[..<total], from: 0.5) < 1e-6)
        #expect(peakError(samples[total...], from: 0) < 1e-6)
        #expect(advances == ["second"])
        #expect(finishes == 1)
        #expect(player.status == .idle)
    }

    @Test func aSongGoesOnAfterAStretchItsFileCantPlay() async throws {
        let second = Self.framesPerSecond
        // The next song is damaged from its very start, which its preload meets first.
        let player = player([
            "first": .init(
                frames: AVAudioFramePosition(4 * second), signal: .ramp,
                unreadable: AVAudioFramePosition(second)..<AVAudioFramePosition(3 * second)),
            "second": .init(
                frames: AVAudioFramePosition(3 * second), signal: .ramp, unreadable: 0..<AVAudioFramePosition(second)),
        ])
        defer { player.stop() }
        var skipped: [String] = []
        var advances: [String] = []
        var errors = 0
        player.onUnreadable = { track, gap in skipped.append("\(track.id) \(gap.start)-\(gap.end)") }
        player.onAdvance = { advances.append($0.id) }
        player.onError = { _, _ in errors += 1 }
        player.load(track("first", frames: 4 * second), next: track("second", frames: 3 * second))
        try await player.prepareForRendering()

        let samples = try render(player, frames: second + second / 2)
        // The second before the gap, then the song from where its audio is good again.
        #expect(abs(samples[second - 1_000] - Float(second - 1_000) / 1_000_000) < 1e-4)
        #expect(abs(samples[second - 1] - Float(second - 1) / 1_000_000) < 1e-5)
        #expect(abs(samples[second] - Float(3 * second) / 1_000_000) < 1e-5)
        #expect(abs(player.position - 3.5) < 0.05)
        #expect(player.currentTrack?.id == "first")
        #expect(advances.isEmpty)

        _ = try render(player, frames: second)
        #expect(player.currentTrack?.id == "second")
        #expect(abs(player.position - 1.5) < 0.05)
        #expect(skipped == ["first 1.0-3.0", "second 0.0-1.0"])
        #expect(advances == ["second"])
        #expect(errors == 0)
        #expect(abs((player.lastEndPosition ?? 0) - 4) < 0.05)
    }

    @Test func aFileShorterThanItsLengthEndsWhereItStopped() async throws {
        let second = Self.framesPerSecond
        let player = player([
            "first": .init(
                frames: AVAudioFramePosition(20 * second), signal: .ramp, endsAt: AVAudioFramePosition(second)),
            "second": .init(frames: AVAudioFramePosition(second), signal: .ramp),
        ])
        defer { player.stop() }
        player.load(track("first", frames: 20 * second), next: track("second", frames: second))
        try await player.prepareForRendering()
        _ = try render(player, frames: second + second / 2)
        #expect(player.currentTrack?.id == "second")
        #expect(abs((player.lastEndPosition ?? 0) - 1) < 0.05)
    }

    @Test func crossfadeMixesBothTonesAndAdvancesAtTheStartOfTheOverlap() async throws {
        let trackFrames = 6 * Self.framesPerSecond
        let player = player(
            [
                "first": .init(
                    frames: AVAudioFramePosition(trackFrames), signal: .sine(frequency: 440, amplitude: 0.2)),
                "second": .init(
                    frames: AVAudioFramePosition(trackFrames), signal: .sine(frequency: 880, amplitude: 0.2)),
            ], settings: settings(crossfade: 2))
        defer { player.stop() }
        var cursor = 0
        var advances: [(String, Int)] = []
        var finishes: [Int] = []
        player.onAdvance = { advances.append(($0.id, cursor)) }
        player.onFinished = { finishes.append(cursor) }
        player.load(
            track("first", frames: trackFrames, album: "one"), next: track("second", frames: trackFrames, album: "two"))
        try await player.prepareForRendering()

        let samples = try render(player, frames: 12 * Self.framesPerSecond) { cursor = $0 }
        #expect(advances.count == 1)
        if let advance = advances.first {
            #expect(advance.0 == "second")
            #expect(abs(advance.1 - 4 * Self.framesPerSecond) <= 1_024)
        }
        #expect(finishes.count == 1)
        if let finish = finishes.first {
            #expect(abs(finish - 10 * Self.framesPerSecond) <= 4_096)
        }
        let overlap = (4 * Self.framesPerSecond)..<(6 * Self.framesPerSecond)
        #expect(projectedAmplitude(samples, range: overlap, frequency: 440) > 0.05)
        #expect(projectedAmplitude(samples, range: overlap, frequency: 880) > 0.05)
        let firstOnly = Self.framesPerSecond..<(3 * Self.framesPerSecond)
        let secondOnly = (7 * Self.framesPerSecond)..<(9 * Self.framesPerSecond)
        #expect(projectedAmplitude(samples, range: firstOnly, frequency: 440) > 0.18)
        #expect(projectedAmplitude(samples, range: firstOnly, frequency: 880) < 0.005)
        #expect(projectedAmplitude(samples, range: secondOnly, frequency: 440) < 0.005)
        #expect(projectedAmplitude(samples, range: secondOnly, frequency: 880) > 0.18)
        #expect(peakError(samples[(10 * Self.framesPerSecond + 4_096)...], from: 0) < 1e-6)
    }

    /// The second song of an album put together from the library and a service has that service's id for it.
    @Test(arguments: ["same", "ext-deezer-album-1"])
    func consecutiveAlbumTracksStayGaplessWhenAlbumCrossfadesAreDisabled(secondAlbum: String) async throws {
        let length = 6 * Self.framesPerSecond
        var configuration = settings(crossfade: 2)
        configuration.crossfadeInsideAlbums = false
        let player = player(
            [
                "first": .init(frames: AVAudioFramePosition(length), signal: .constant(0.5)),
                "second": .init(frames: AVAudioFramePosition(length), signal: .constant(0.5)),
            ], settings: configuration)
        defer { player.stop() }
        var cursor = 0
        var advances: [Int] = []
        var finishes: [Int] = []
        player.onAdvance = { _ in advances.append(cursor) }
        player.onFinished = { finishes.append(cursor) }
        var first = track("first", frames: length, album: "same")
        var second = track("second", frames: length, album: secondAlbum)
        first.album = "Album"
        second.album = "album"
        player.load(first, next: second)
        try await player.prepareForRendering()

        let total = 2 * length
        let samples = try render(player, frames: total + 4_096) { cursor = $0 }
        #expect(peakError(samples[..<total], from: 0.5) < 1e-6)
        #expect(peakError(samples[total...], from: 0) < 1e-6)
        #expect(advances.count == 1)
        if let advance = advances.first { #expect(abs(advance - length) <= 1_024) }
        #expect(finishes.count == 1)
        if let finish = finishes.first { #expect(abs(finish - total) <= 1_024) }
    }

    @Test func tracksShorterThanTwiceTheFadePlayWithoutAnOverlap() async throws {
        let length = 3 * Self.framesPerSecond
        let player = player(
            [
                "first": .init(frames: AVAudioFramePosition(length), signal: .constant(0.5)),
                "second": .init(frames: AVAudioFramePosition(length), signal: .constant(0.5)),
            ], settings: settings(crossfade: 2))
        defer { player.stop() }
        var advances: [String] = []
        var finishes = 0
        player.onAdvance = { advances.append($0.id) }
        player.onFinished = { finishes += 1 }
        player.load(track("first", frames: length, album: "one"), next: track("second", frames: length, album: "two"))
        try await player.prepareForRendering()

        let total = 2 * length
        let samples = try render(player, frames: total + 4_096)
        #expect(peakError(samples[..<total], from: 0.5) < 1e-6)
        #expect(peakError(samples[total...], from: 0) < 1e-6)
        #expect(advances == ["second"])
        #expect(finishes == 1)
    }

    @Test(arguments: EqualizerSettings.Preset.allCases)
    func presetValuesMatchTheEqualizerControls(_ preset: EqualizerSettings.Preset) {
        let bands: [Float]
        let preamp: Float
        switch preset {
        case .flat, .custom:
            bands = Array(repeating: 0, count: 10)
            preamp = 0
        case .bassBoost:
            bands = [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]
            preamp = -4
        case .vocal:
            bands = [-2, -2, -1, 0, 2, 3, 3, 2, 0, -1]
            preamp = -2
        case .acoustic:
            bands = [3, 3, 2, 1, 1, 1, 2, 2, 2, 1]
            preamp = -2
        case .lateNight:
            bands = [2, 2, 1, 0, 0, 0, -1, -2, -3, -4]
            preamp = -2
        }
        let result = EqualizerSettings.preset(preset)
        #expect(result.preset == preset)
        #expect(result.bands == bands)
        #expect(result.preamp == preamp)
    }

    private func renderedRMS(
        equalizer: EqualizerSettings = .flat, normalization: PlaybackSettings.Normalization = .off,
        trackGain: Float? = nil, albumGain: Float? = nil
    ) async throws -> Double {
        var configuration = settings()
        configuration.equalizer = equalizer
        configuration.normalization = normalization
        let length = 2 * Self.framesPerSecond
        let player = player(
            [
                "tone": .init(frames: AVAudioFramePosition(length), signal: .sine(frequency: 1_000, amplitude: 0.05))
            ], settings: configuration)
        defer { player.stop() }
        player.load(track("tone", frames: length, trackGain: trackGain, albumGain: albumGain), next: nil)
        try await player.prepareForRendering()
        let samples = try render(player, frames: Self.framesPerSecond)
        return rms(samples[4_410...])
    }

    @Test func equalizerBandAndPreampGainsAffectRenderedAudio() async throws {
        let flat = try await renderedRMS()
        var boost = EqualizerSettings.preset(.custom)
        boost.bands[5] = 12
        let boosted = try await renderedRMS(equalizer: boost)
        var preamp = EqualizerSettings.flat
        preamp.preamp = -6
        let reduced = try await renderedRMS(equalizer: preamp)
        let lateNight = try await renderedRMS(equalizer: .preset(.lateNight))

        #expect(abs(20 * log10(boosted / flat) - 12) < 1.5)
        #expect(abs(20 * log10(reduced / flat) + 6) < 0.5)
        #expect(abs(20 * log10(lateNight / flat) + 2) < 1)
    }

    @Test func normalizationSelectsTheSongGainAlbumGainOrNoGain() async throws {
        let unadjusted = try await renderedRMS(normalization: .off, trackGain: -6, albumGain: -12)
        let song = try await renderedRMS(normalization: .track, trackGain: -6, albumGain: -12)
        let album = try await renderedRMS(normalization: .album, trackGain: -6, albumGain: -12)
        let boosted = try await renderedRMS(normalization: .track, trackGain: 6)
        let fallback = try await renderedRMS(normalization: .album, trackGain: -6)
        #expect(abs(20 * log10(song / unadjusted) + 6) < 0.1)
        #expect(abs(20 * log10(album / unadjusted) + 12) < 0.1)
        #expect(abs(20 * log10(boosted / unadjusted) - 6) < 0.1)
        #expect(abs(20 * log10(fallback / unadjusted) + 6) < 0.1)
    }

    /// Streamed songs played far louder than the levelled library songs around them, and a
    /// measured value arriving mid-song should be eased to.
    @Test func aStreamedSongPlaysAtTheStandInLevelUntilItsMeasuredOneArrivesAndEasesToIt() async throws {
        var configuration = settings()
        configuration.normalization = .track
        let length = 6 * Self.framesPerSecond
        let tone = EngineTestSourceSpec(
            frames: AVAudioFramePosition(length), signal: .sine(frequency: 1_000, amplitude: 0.05))

        // A library song without a correction plays as mastered; a streamed one at the stand-in.
        let library = player(["tone": tone], settings: configuration)
        library.load(track("tone", frames: length), next: nil)
        try await library.prepareForRendering()
        let masteredSamples = try render(library, frames: Self.framesPerSecond)
        let mastered = rms(masteredSamples[4_410...])
        library.stop()

        let streamed = player(["ext-tone": tone], settings: configuration)
        defer { streamed.stop() }
        streamed.unmeasuredStreamGain = -9
        streamed.load(track("ext-tone", frames: length), next: nil)
        try await streamed.prepareForRendering()
        let standInSamples = try render(streamed, frames: Self.framesPerSecond)
        let standIn = rms(standInSamples[4_410...])
        #expect(abs(20 * log10(standIn / mastered) + 9) < 0.1)

        // Its measured value arrives: half a second on it is part of the way there, and it ends on the value.
        streamed.setMeasuredGain(-5, forTrackID: "ext-tone", easingOver: 1)
        let easing = try render(streamed, frames: 2 * Self.framesPerSecond)
        let midway = 20 * log10(rms(easing[19_845..<24_255]) / mastered)
        #expect(midway > -8.5 && midway < -5.5)
        #expect(abs(20 * log10(rms(easing[(Self.framesPerSecond + 8_820)...]) / mastered) + 5) < 0.1)
    }

    @Test func outputVolumeRampReachesSilenceAtTheEndOfRenderedTime() async throws {
        let length = 4 * Self.framesPerSecond
        let player = player(["tone": .init(frames: AVAudioFramePosition(length), signal: .constant(0.5))])
        defer { player.stop() }
        player.load(track("tone", frames: length), next: nil)
        try await player.prepareForRendering()
        _ = try render(player, frames: 4_096)

        player.setOutputVolume(0, rampDuration: 1)
        let ramp = try render(player, frames: Self.framesPerSecond)
        let quarter = Self.framesPerSecond / 4
        #expect(rms(ramp[quarter..<(2 * quarter)]) > rms(ramp[(2 * quarter)..<(3 * quarter)]))
        #expect(rms(ramp.prefix(quarter)) > 0.4)
        #expect(rms(ramp.suffix(quarter)) < 0.1)
        let silence = try render(player, frames: 4_096)
        #expect(peakError(silence[1_024...], from: 0) < 1e-6)
    }

    @Test func outputVolumeRestoresAfterPausingAtTheEndOfAFade() async throws {
        let length = 4 * Self.framesPerSecond
        let player = player(["tone": .init(frames: AVAudioFramePosition(length), signal: .constant(0.5))])
        defer { player.stop() }
        player.load(track("tone", frames: length), next: nil)
        try await player.prepareForRendering()
        player.setOutputVolume(0, rampDuration: 0.25)
        _ = try render(player, frames: Self.framesPerSecond / 4 + 4_096)
        player.pause()
        let pausedPosition = player.position

        player.setOutputVolume(1)
        #expect(peakError(try render(player, frames: 512)[...], from: 0) < 1e-6)
        #expect(player.position == pausedPosition)
        player.play()
        let restored = try render(player, frames: 4_096)
        #expect(peakError(restored[2_048...], from: 0.5) < 1e-6)
    }

    @Test func seekUpdatesPositionAndStartsAtTheRequestedSourceFrame() async throws {
        let length = 5 * Self.framesPerSecond
        let player = player(["ramp": .init(frames: AVAudioFramePosition(length), signal: .ramp)])
        defer { player.stop() }
        player.load(track("ramp", frames: length), next: nil)
        try await player.prepareForRendering()
        _ = try render(player, frames: 2_048)

        player.seek(to: 2)
        #expect(abs(player.position - 2) < 1 / Self.sampleRate)
        try await player.prepareForRendering()
        #expect(abs(player.position - 2) < 1 / Self.sampleRate)
        let samples = try render(player, frames: 1)
        let first = try #require(samples.first)
        #expect(abs(Double(first) * 1_000_000 - 88_200) <= 1)
    }

    @Test func fileSeeksRetainTheSourceAndResetItsRemainingLength() async throws {
        let length = 5 * Self.framesPerSecond
        let opened = EngineSourceOpenCount()
        let sources = engineTestSources(["ramp": .init(frames: AVAudioFramePosition(length), signal: .ramp)])
        let player = AudioPlayer(
            resolver: EngineTestResolver(), settings: settings(),
            sources: PCMSourceFactory { stream, startAt in
                opened.increment()
                return try sources.open(stream, startAt)
            },
            rendering: .offline(sampleRate: Self.sampleRate)
        )
        defer { player.stop() }
        player.load(track("ramp", frames: length), next: nil)
        try await player.prepareForRendering()
        _ = try render(player, frames: 1_024)

        player.seek(to: 2)
        try await player.prepareForRendering()
        let forward = try #require(try render(player, frames: 1).first)
        #expect(abs(Double(forward) * 1_000_000 - 88_200) <= 1)

        player.seek(to: 0.25)
        try await player.prepareForRendering()
        let start = Self.framesPerSecond / 4
        let remaining = length - start
        let samples = try render(player, frames: remaining + 1_024)
        var error: Float = 0
        for index in 0..<remaining {
            error = max(error, abs(samples[index] - Float(Double(start + index) / 1_000_000)))
        }
        #expect(error < 1e-6)
        #expect(peakError(samples[remaining...], from: 0) < 1e-6)
        #expect(opened.value == 1)
        #expect(player.status == .idle)
    }

    @Test func decodingWorkerResumesTheRetainedSourceAfterReachingItsEnd() async throws {
        let length: AVAudioFramePosition = 4_410
        let opened = EngineSourceOpenCount()
        let sources = engineTestSources(["ramp": .init(frames: length, signal: .ramp)])
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2))
        let feeder = EngineFeeder(
            stream: .file(url: URL(filePath: "/engine-tests/ramp"), headers: [:], container: "pcm"),
            startTime: 0, format: format,
            factory: PCMSourceFactory { stream, startAt in
                opened.increment()
                return try sources.open(stream, startAt)
            }, offline: false
        )
        defer { feeder.cancel() }
        feeder.request(through: length)
        for _ in 0..<200 {
            if feeder.snapshot.ended { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(feeder.snapshot.ended)
        _ = feeder.takeReady()

        let target: AVAudioFramePosition = 1_100
        feeder.seek(to: Double(target) / Self.sampleRate)
        feeder.request(through: length)
        for _ in 0..<200 {
            if feeder.snapshot.ended { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(feeder.snapshot.ended)
        let chunks = feeder.takeReady()
        let first = try #require(chunks.first)
        let channels = try #require(first.buffer.floatChannelData)
        #expect(first.offset == 0)
        #expect(abs(channels[0][0] - Float(Double(target) / 1_000_000) * engineDeckGain) < 1e-6)
        #expect(feeder.snapshot.generated == length - target)
        #expect(opened.value == 1)
    }

    @Test func transcodeSeeksUseTheRetainedSourcesTimeline() async throws {
        struct TranscodeResolver: StreamResolving {
            func source(for track: PlayableTrack) async throws -> StreamSource {
                .transcode(url: URL(filePath: "/engine-tests/\(track.id)"), headers: [:], container: "pcm")
            }
        }
        let length = 5 * Self.framesPerSecond
        let opened = EngineSourceOpenCount()
        let sources = engineTestSources(["ramp": .init(frames: AVAudioFramePosition(length), signal: .ramp)])
        let player = AudioPlayer(
            resolver: TranscodeResolver(), settings: settings(),
            sources: PCMSourceFactory { stream, startAt in
                opened.increment()
                return try sources.open(stream, startAt)
            },
            rendering: .offline(sampleRate: Self.sampleRate)
        )
        defer { player.stop() }
        player.load(track("ramp", frames: length), next: nil, startAt: 1)
        try await player.prepareForRendering()
        _ = try render(player, frames: 1_024)

        player.seek(to: 3)
        try await player.prepareForRendering()
        let first = try #require(try render(player, frames: 1).first)
        #expect(abs(Double(first) * 1_000_000 - 132_300) <= 1)
        #expect(opened.value == 1)
    }

    @Test func manualSkipStartsTheNextTrackAndEmitsOneAdvance() async throws {
        let length = 2 * Self.framesPerSecond
        let player = player([
            "first": .init(frames: AVAudioFramePosition(length), signal: .constant(0.2)),
            "second": .init(frames: AVAudioFramePosition(length), signal: .constant(0.7)),
        ])
        defer { player.stop() }
        var advances: [String] = []
        player.onAdvance = { advances.append($0.id) }
        player.load(track("first", frames: length), next: track("second", frames: length))
        try await player.prepareForRendering()
        let first = try render(player, frames: 512)
        #expect(peakError(first[...], from: 0.2) < 1e-6)

        player.skipToNext()
        try await player.prepareForRendering()
        let second = try render(player, frames: 512)
        #expect(peakError(second[...], from: 0.7) < 1e-6)
        #expect(player.currentTrack?.id == "second")
        #expect(advances == ["second"])
    }

    @Test func aNextSongWithNoAudioYetTakesOverWhenTheCurrentOneEnds() async throws {
        let length = Self.framesPerSecond / 2
        let gate = EngineResolveGate()
        let player = AudioPlayer(
            resolver: EngineGatedResolver(gatedID: "second", gate: gate), settings: settings(),
            sources: engineTestSources([
                "first": .init(frames: AVAudioFramePosition(length), signal: .constant(0.2)),
                "second": .init(frames: AVAudioFramePosition(length), signal: .constant(0.7)),
            ]),
            rendering: .offline(sampleRate: Self.sampleRate)
        )
        defer {
            gate.open()
            player.stop()
        }
        var advances: [String] = []
        player.onAdvance = { advances.append($0.id) }
        player.load(track("first", frames: length), next: nil)
        try await player.prepareForRendering()
        // The server hasn't answered for the next song by the time this one ends.
        player.setNext(track("second", frames: length))
        let first = try render(player, frames: length)
        #expect(peakError(first[...], from: 0.2) < 1e-6)
        // Past the end, the second song is current and still waiting for its source.
        let waiting = #expect(throws: AudioEngineFailure.self) { try player.render(frames: 512) }
        if case .sourceNotReady? = waiting {} else { Issue.record("The second song should be waiting for its source") }
        #expect(player.currentTrack?.id == "second")
        #expect(advances == ["second"])
        #expect(player.status != .playing)

        gate.open()
        try await player.prepareForRendering()
        let second = try render(player, frames: 512)
        #expect(peakError(second[...], from: 0.7) < 1e-6)
        #expect(advances == ["second"])
    }

    @Test func aSongWhoseAudioIsEmptyFailsInsteadOfSkippingSilently() async throws {
        let length = Self.framesPerSecond
        let player = player([
            "empty": .init(frames: 0, signal: .constant(0.2)),
            "second": .init(frames: AVAudioFramePosition(length), signal: .constant(0.7)),
        ])
        defer { player.stop() }
        var errors: [String] = []
        player.onError = { track, error in
            if case AudioEngineFailure.emptyAudio = error { errors.append(track.id) }
        }
        // The library says three minutes; the file holds nothing.
        let empty = PlayableTrack(id: "empty", title: "empty", artist: "Test artist", duration: 180)
        player.load(empty, next: track("second", frames: length))
        try await player.prepareForRendering()
        _ = try render(player, frames: 4_096)
        #expect(errors == ["empty"])
        #expect(player.currentTrack?.id == "second")
    }

    @Test func aFailedNextSourceFinishesTheCurrentTrackBeforeReportingTheFailure() async throws {
        let length = Self.framesPerSecond
        let player = player([
            "first": .init(frames: AVAudioFramePosition(length), signal: .constant(0.2)),
            "second": .init(frames: AVAudioFramePosition(length), signal: .constant(0.7), failsToOpen: true),
        ])
        defer { player.stop() }
        var events: [String] = []
        player.onError = { track, _ in events.append("error:\(track.id)") }
        player.onFinished = { events.append("finished") }
        player.load(track("first", frames: length), next: track("second", frames: length))
        try await player.prepareForRendering()
        #expect(events.isEmpty)
        #expect(player.status == .playing)

        let samples = try render(player, frames: length + 4_096)
        #expect(peakError(samples[..<length], from: 0.2) < 1e-6)
        #expect(peakError(samples[length...], from: 0) < 1e-6)
        #expect(events == ["error:second", "finished"])
        switch player.status {
        case .failed:
            break
        default:
            Issue.record("The queued source failure should remain visible after finishing")
        }
    }

    /// Preloading starts 30 seconds before the change; a server slow to answer timed it out, and the stale
    /// failure was reported at the change instead of asking again.
    @Test func aNextSongWhosePreloadFailsOnTheConnectionIsTriedAgainBeforeTheChange() async throws {
        let length = Self.framesPerSecond
        let resolver = FlakyResolver(failingID: "second")
        let player = AudioPlayer(
            resolver: resolver, settings: settings(),
            sources: engineTestSources([
                "first": .init(frames: AVAudioFramePosition(length), signal: .constant(0.2)),
                "second": .init(frames: AVAudioFramePosition(length), signal: .constant(0.7)),
            ]),
            rendering: .offline(sampleRate: Self.sampleRate)
        )
        defer { player.stop() }
        var errors: [String] = []
        var advances: [String] = []
        player.onError = { track, _ in errors.append(track.id) }
        player.onAdvance = { advances.append($0.id) }
        player.load(track("first", frames: length), next: track("second", frames: length))
        try await player.prepareForRendering()
        #expect(resolver.attempts == 2)

        let samples = try render(player, frames: 2 * length)
        #expect(peakError(samples[..<length], from: 0.2) < 1e-6)
        #expect(peakError(samples[length...], from: 0.7) < 1e-6)
        #expect(errors.isEmpty)
        #expect(advances == ["second"])
    }

    /// The decoder reads seconds ahead; a stream that failed cut off the audio it had already decoded.
    @Test func aStreamFailurePlaysTheAudioAlreadyDecodedBeforeReportingIt() async throws {
        let length = 4 * Self.framesPerSecond
        let failsAt = 8 * 8_192
        let player = player([
            "broken": .init(
                frames: AVAudioFramePosition(length), signal: .constant(0.5),
                readFailureAt: AVAudioFramePosition(failsAt))
        ])
        defer { player.stop() }
        var cursor = 0
        var reportedAt: [Int] = []
        var finishes = 0
        player.onError = { _, _ in reportedAt.append(cursor) }
        player.onFinished = { finishes += 1 }
        player.load(track("broken", frames: length), next: nil)
        try await player.prepareForRendering()
        // The decoder has already reached the failing read, about a second and a half in.
        #expect(reportedAt.isEmpty)
        #expect(player.status == .playing)

        let samples = try render(player, frames: 2 * Self.framesPerSecond) { cursor = $0 }
        let audible = samples.firstIndex { abs($0 - 0.5) > 1e-6 } ?? samples.count
        // What was decoded before the failing read plays. The decoder converts 8,192 frames at a time, and a read
        // that fails loses the conversion it was part of, so up to two of those may be missing.
        #expect(audible >= failsAt - 16_384 && audible <= failsAt)
        #expect(peakError(samples[audible...], from: 0) < 1e-6)
        #expect(reportedAt.count == 1)
        if let reported = reportedAt.first { #expect(reported >= audible - 1_024) }
        #expect(finishes == 1)
    }

    @Test func pauseResumeAndStopKeepThePlaybackPositionConsistent() async throws {
        let length = 2 * Self.framesPerSecond
        let player = player(["first": .init(frames: AVAudioFramePosition(length), signal: .constant(0.25))])
        defer { player.stop() }
        player.load(track("first", frames: length), next: nil, autoplay: false)
        try await player.prepareForRendering()
        #expect(player.status == .paused)
        #expect(peakError(try render(player, frames: 512)[...], from: 0) < 1e-6)
        #expect(player.position == 0)

        player.play()
        #expect(peakError(try render(player, frames: 512)[...], from: 0.25) < 1e-6)
        let position = player.position
        #expect(abs(position - 512 / Self.sampleRate) < 1 / Self.sampleRate)
        player.pause()
        #expect(player.status == .paused)
        #expect(peakError(try render(player, frames: 512)[...], from: 0) < 1e-6)
        #expect(player.position == position)
        player.play()
        #expect(peakError(try render(player, frames: 512)[...], from: 0.25) < 1e-6)
        player.stop()
        #expect(player.status == .idle)
        #expect(player.position == 0)
        #expect(player.currentTrack == nil)
    }

    @Test func replacingTheNextTrackDiscardsThePreviouslyPreparedAudio() async throws {
        let length = 2 * Self.framesPerSecond
        let player = player([
            "first": .init(frames: AVAudioFramePosition(length), signal: .constant(0.2)),
            "discarded": .init(frames: AVAudioFramePosition(length), signal: .constant(0.4)),
            "replacement": .init(frames: AVAudioFramePosition(length), signal: .constant(0.6)),
        ])
        defer { player.stop() }
        var advances: [String] = []
        player.onAdvance = { advances.append($0.id) }
        player.load(track("first", frames: length), next: track("discarded", frames: length))
        try await player.prepareForRendering()
        player.setNext(track("replacement", frames: length))
        try await player.prepareForRendering()
        player.skipToNext()
        try await player.prepareForRendering()

        let samples = try render(player, frames: 512)
        #expect(peakError(samples[...], from: 0.6) < 1e-6)
        #expect(advances == ["replacement"])
    }

    @Test func applyingNormalizationChangesTheRenderedGain() async throws {
        let length = 2 * Self.framesPerSecond
        let player = player(["first": .init(frames: AVAudioFramePosition(length), signal: .constant(0.2))])
        defer { player.stop() }
        player.load(track("first", frames: length, trackGain: -6), next: nil)
        try await player.prepareForRendering()
        let unadjusted = try render(player, frames: 512)
        var configuration = settings()
        configuration.normalization = .track
        player.apply(configuration)
        let adjusted = try render(player, frames: 4_096)

        #expect(player.settings == configuration)
        #expect(abs(20 * log10(rms(adjusted[2_048...]) / rms(unadjusted[...])) + 6) < 0.1)
    }

    @Test func replacingScheduledNextAudioPreservesTheCurrentSongsExactPosition() async throws {
        let length = 2 * Self.framesPerSecond
        let player = self.player([
            "first": .init(frames: AVAudioFramePosition(length), signal: .ramp),
            "discarded": .init(frames: AVAudioFramePosition(length), signal: .constant(0.4)),
            "replacement": .init(frames: AVAudioFramePosition(length), signal: .constant(0.6)),
        ])
        defer { player.stop() }
        player.load(track("first", frames: length), next: track("discarded", frames: length))
        try await player.prepareForRendering()
        let consumed = 12_345
        _ = try render(player, frames: consumed)
        player.setNext(track("replacement", frames: length))
        try await player.prepareForRendering()

        let remaining = length - consumed
        let samples = try render(player, frames: remaining + 1_024)
        var error: Float = 0
        for index in 0..<remaining {
            error = max(error, abs(samples[index] - Float(Double(index + consumed) / 1_000_000)))
        }
        #expect(error < 1e-6)
        #expect(peakError(samples[remaining...], from: 0.6) < 1e-6)
        #expect(player.currentTrack?.id == "replacement")
    }

    @Test func seekingDuringAnOverlapKeepsTheIncomingSongAndFollowingPreload() async throws {
        let length = 6 * Self.framesPerSecond
        let player = self.player(
            [
                "first": .init(frames: AVAudioFramePosition(length), signal: .constant(0.2)),
                "second": .init(frames: AVAudioFramePosition(length), signal: .constant(0.6)),
                "third": .init(frames: AVAudioFramePosition(length), signal: .constant(0.8)),
            ], settings: settings(crossfade: 2))
        defer { player.stop() }
        var advances: [String] = []
        player.onAdvance = { advances.append($0.id) }
        player.load(track("first", frames: length, album: "one"), next: track("second", frames: length, album: "two"))
        try await player.prepareForRendering()
        _ = try render(player, frames: 4 * Self.framesPerSecond + 1_024)
        #expect(player.currentTrack?.id == "second")
        player.setNext(track("third", frames: length))
        try await player.prepareForRendering()

        player.seek(to: 2)
        #expect(player.position == 2)
        try await player.prepareForRendering()
        // The mixer smooths the deck's jump from its crossfade level back to full volume over the
        // first few ms (measured: 0.599925 → 0.6, about −0.001 dB), so this one allows 1e-3.
        #expect(peakError(try render(player, frames: 1_024)[...], from: 0.6) < 1e-3)
        player.skipToNext()
        try await player.prepareForRendering()
        #expect(peakError(try render(player, frames: 1_024)[...], from: 0.8) < 1e-6)
        #expect(advances == ["second", "third"])
    }

    @Test func editedEqualizerBandsSelectCustomAndSettingsAreClamped() {
        let player = self.player([:])
        defer { player.stop() }
        var configuration = settings(crossfade: 30)
        configuration.equalizer = .preset(.bassBoost)
        configuration.equalizer.bands[0] = 30
        configuration.equalizer.preamp = -30
        player.apply(configuration)

        #expect(player.settings.crossfadeSeconds == 12)
        #expect(player.settings.equalizer.bands[0] == 12)
        #expect(player.settings.equalizer.preamp == -12)
        #expect(player.settings.equalizer.preset == .custom)
    }
}

/// Fails one song's first resolution on the connection, as a server too slow to answer does, and resolves it after.
private final class FlakyResolver: StreamResolving, Sendable {
    let failingID: String
    private let count = Mutex(0)

    init(failingID: String) { self.failingID = failingID }

    var attempts: Int { count.withLock { $0 } }

    func source(for track: PlayableTrack) async throws -> StreamSource {
        if track.id == failingID {
            let attempt = count.withLock { value in
                value += 1
                return value
            }
            if attempt == 1 { throw URLError(.timedOut) }
        }
        return try await EngineTestResolver().source(for: track)
    }
}

private final class EngineSourceOpenCount: Sendable {
    private let count = Mutex(0)

    var value: Int { count.withLock { $0 } }

    func increment() {
        count.withLock { $0 += 1 }
    }
}
