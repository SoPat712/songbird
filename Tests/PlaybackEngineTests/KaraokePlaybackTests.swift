import AVFAudio
import CoreML
import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.serialized, .patientLimit)
@MainActor
struct KaraokePlaybackTests {
    private let rate = 44_100

    @Test(arguments: [0.25, 20.0])
    func aHeldSongReleasesAtItsEndOnceTheFinalStemsAreScheduled(seconds: TimeInterval) async throws {
        let queue = KaraokeSchedulingQueue()
        let karaoke = KaraokePlayback()
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer {
            karaoke.cancelStreams()
            graph.stop()
            queue.runAll()
        }
        graph.enqueueStemOperation = queue.enqueue
        let song = try song(for: graph, seconds: seconds)
        let tail = max(0, song.snapshot.generated - Int64(rate / 4))
        karaoke.useSeparator(stemStreamIdentity)
        karaoke.setEnabled(true)
        let held = karaoke.holdsStart(song, graph: graph, at: tail)
        #expect(held)

        karaoke.feed(song, graph: graph, at: 0)
        await karaoke.settle()
        try #require(queue.pendingCount > 0)
        let waitingForScheduling = karaoke.holdsStart(song, graph: graph, at: tail)
        #expect(waitingForScheduling)
        queue.runAll()

        song.snapshot.ended = false
        let waitingForEnd = karaoke.holdsStart(song, graph: graph, at: tail)
        #expect(waitingForEnd)
        song.snapshot.ended = true
        let resumed = karaoke.holdsStart(song, graph: graph, at: tail)
        #expect(!resumed)
        #expect(!karaoke.isHolding)
    }

    @Test(arguments: [0.0, 3.0])
    func enablingWhileTheModelLoadsHoldsUntilStemsCoverThePlayhead(startAt: TimeInterval) async throws {
        let karaoke = KaraokePlayback()
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer {
            karaoke.setEnabled(false)
            graph.stop()
        }
        let song = try song(for: graph, startAt: startAt)
        karaoke.configure(url: URL(filePath: "/unused models/main.mlmodelc"), computeUnits: .cpuAndGPU)
        karaoke.setEnabled(true)
        #expect(karaoke.state == .loading)
        let held = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(held)
        #expect(karaoke.isHolding)

        karaoke.setEnabled(false)
        #expect(!karaoke.isHolding)
        let disabled = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(!disabled)
        karaoke.setEnabled(true)
        let reenabled = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(reenabled)

        karaoke.useSeparator(stemStreamIdentity)
        let waitingForStems = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(waitingForStems)
        karaoke.feed(song, graph: graph, at: 0)
        await karaoke.settle()
        let resumed = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(!resumed)
        #expect(!karaoke.isHolding)
    }

    @Test func aSoughtSongWaitsForPlayerCoverageEvenIfTheGraphIsPlaying() async throws {
        let queue = KaraokeSchedulingQueue()
        let karaoke = KaraokePlayback()
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer {
            karaoke.cancelStreams()
            graph.stop()
            queue.runAll()
        }
        graph.enqueueStemOperation = queue.enqueue
        let song = try song(for: graph, startAt: 12)
        karaoke.useSeparator(stemStreamIdentity)
        karaoke.setEnabled(true)
        karaoke.feed(song, graph: graph, at: 0)
        await karaoke.settle()
        try #require(queue.pendingCount > 0)
        let waiting = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(waiting)

        // The offline transport can start before stems arrive; its playing flag cannot prove song coverage.
        try graph.start()
        let stillWaiting = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(stillWaiting)
        queue.runAll()
        let ready = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(!ready)
    }

    @Test func aShortCachedTailCannotReleaseASeekBeforeTheFollowingStemsReachTheirPlayers() async throws {
        let queue = KaraokeSchedulingQueue()
        let karaoke = KaraokePlayback()
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer {
            karaoke.cancelStreams()
            graph.stop()
            queue.runAll()
        }
        graph.enqueueStemOperation = queue.enqueue
        let original = try song(for: graph, availableSeconds: 9)
        karaoke.useSeparator(stemStreamIdentity)
        karaoke.setEnabled(true)
        karaoke.feed(original, graph: graph, at: 0)
        await karaoke.settle()
        queue.runAll()

        karaoke.cancelStreams(clearReservations: true)
        graph.flush()
        let target = Double(StemSegmentPlan.stride) / Double(rate) - 0.125
        let sought = try song(for: graph, startAt: target)
        karaoke.feed(sought, graph: graph, at: 0)
        await karaoke.settle()
        try #require(queue.pendingCount > 1)
        let scheduledTail = queue.runNext()
        try #require(scheduledTail)
        let waitingForFollowingStems = karaoke.holdsStart(sought, graph: graph, at: 0)
        #expect(waitingForFollowingStems)
        karaoke.cancelStreams()
        karaoke.feed(sought, graph: graph, at: 0)
        await karaoke.settle()
        let waitingForReplacementStems = karaoke.holdsStart(sought, graph: graph, at: 0)
        #expect(waitingForReplacementStems)
        queue.runAll()
        let ready = karaoke.holdsStart(sought, graph: graph, at: 0)
        #expect(!ready)
    }

    @Test func enablingDuringPlaybackDoesNotHoldWhileCancellationJoinsAhead() async throws {
        let queue = KaraokeSchedulingQueue()
        let karaoke = KaraokePlayback()
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer {
            karaoke.cancelStreams()
            graph.stop()
            queue.runAll()
        }
        graph.enqueueStemOperation = queue.enqueue
        let song = try song(for: graph)
        try graph.start()
        karaoke.setEnabled(true, joining: song)
        let waitingForModel = karaoke.holdsStart(song, graph: graph, at: Int64(rate))
        #expect(!waitingForModel)
        karaoke.useSeparator(stemStreamIdentity)
        karaoke.feed(song, graph: graph, at: Int64(rate))
        let waitingForSeparation = karaoke.holdsStart(song, graph: graph, at: Int64(rate))
        #expect(!waitingForSeparation)
        await karaoke.settle()
        let waitingForPlayers = karaoke.holdsStart(song, graph: graph, at: Int64(rate))
        #expect(!waitingForPlayers)
        queue.runAll()
        let joined = karaoke.holdsStart(song, graph: graph, at: Int64(2 * rate))
        #expect(!joined)

        karaoke.cancelStreams(clearReservations: true)
        graph.flush()
        let sought = try self.song(for: graph, startAt: 12)
        karaoke.feed(sought, graph: graph, at: 0)
        await karaoke.settle()
        let waitingAfterSeek = karaoke.holdsStart(sought, graph: graph, at: 0)
        #expect(waitingAfterSeek)
    }

    /// The model can take most of a minute to load the first time. A song that plays on meanwhile isn't stopped because it
    /// goes over to another source.
    @Test func aSongKaraokeHasNotJoinedYetPlaysOnFromAnotherSource() throws {
        let karaoke = KaraokePlayback()
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer {
            karaoke.setEnabled(false)
            graph.stop()
        }
        let song = try song(for: graph)
        karaoke.configure(url: URL(filePath: "/unused models/main.mlmodelc"), computeUnits: .cpuAndGPU)
        karaoke.setEnabled(true, joining: song)
        let chosen = try self.song(for: graph)
        chosen.waitingStems = "chosen"
        let joins = karaoke.isJoining(song)
        karaoke.cancelStreams(clearReservations: true)
        karaoke.sourceChanged(to: chosen, joins: joins)
        let holds = karaoke.holdsStart(chosen, graph: graph, at: 0)
        #expect(!holds)
        #expect(chosen.stemsID == chosen.track.id)
    }

    @Test func fullLevelsLeaveTheOriginalOutputBitExact() async throws {
        let original = player(signal: .sine(frequency: 997, amplitude: 0.2))
        let karaoke = player(signal: .sine(frequency: 997, amplitude: 0.2))
        defer {
            original.stop()
            karaoke.stop()
        }
        karaoke.useKaraokeSeparator(stemStreamIdentity)
        karaoke.karaoke = KaraokeSettings()
        original.load(track(), next: nil)
        karaoke.load(track(), next: nil)
        try await original.prepareForRendering()
        try await karaoke.prepareKaraokeForRendering()
        let expected = try samples(original, frames: rate)
        let actual = try samples(karaoke, frames: rate)
        #expect(actual.map(\.bitPattern) == expected.map(\.bitPattern))
    }

    @Test func vocalsAreCancelledAndLevelChangesRampForThirtyMilliseconds() async throws {
        let audio = player(signal: .constant(0.25))
        defer { audio.stop() }
        audio.useKaraokeSeparator(stemStreamIdentity)
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(), next: nil)
        try await audio.prepareKaraokeForRendering()
        let quiet = try samples(audio, frames: 8_192)
        #expect(rms(Array(quiet[(rate / 10)...])) / 0.25 < 0.001)

        audio.karaoke = KaraokeSettings(vocals: 1)
        let ramp = try samples(audio, frames: rate / 20)
        let rampFrames = Int((Double(rate) * 0.03).rounded())
        #expect(abs(ramp[0]) < 1e-5)
        let midpoint = 0.25 * Float(rampFrames / 2) / Float(rampFrames)
        #expect(abs(ramp[rampFrames / 2] - midpoint) < 2e-5)
        #expect(abs(ramp[rampFrames] - 0.25) < 1e-6)
        let largestStep = zip(ramp, ramp.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        #expect(largestStep < 0.25 / Float(rampFrames) + 2e-6)
    }

    @Test(arguments: [4, 6], [44_100.0, 48_000.0])
    func residualSongsRenderSilenceVocalRemovalAndTheOriginal(sourceCount: Int, sampleRate: Double) throws {
        let cases: [(KaraokeSettings, [Float])] = [
            (KaraokeSettings(vocals: 0, drums: 0, bass: 0, other: 0, guitar: 0, piano: 0), [0, 0, 0, 0, 0, 0]),
            (KaraokeSettings(vocals: 0), [1, 1, 1, 0, 1, 1]),
            (KaraokeSettings(), [1, 1, 1, 1, 1, 1]),
        ]
        for deck in 0..<2 {
            for (settings, levels) in cases {
                let graph = try AudioGraph(rendering: .offline(sampleRate: sampleRate), includesStems: true)
                defer { graph.stop() }
                let fixture = try residualFixture(format: graph.format, sourceCount: sourceCount)
                graph.setKaraoke(settings)
                scheduleOriginal(fixture.original, graph: graph, deck: deck)
                _ = scheduleStems(fixture.stems, graph: graph, deck: deck)
                try graph.start()
                let output = try samples(graph, frames: Int(sampleRate) / 2)
                for channel in 0..<2 {
                    let expected = retainedSamples(fixture, levels: levels, channel: channel)
                    let worst = zip(output[channel], expected).map { abs($0 - $1) }.max() ?? 0
                    #expect(worst < 2e-6)
                    if levels.allSatisfy({ $0 == 0 }) {
                        let original = try #require(fixture.original.floatChannelData)
                        let reference = Array(
                            UnsafeBufferPointer(start: original[channel], count: output[channel].count))
                        #expect(rms(output[channel]) / rms(reference) < 0.001)
                        #expect(abs(output[channel][0]) < 1e-6)
                    }
                }
            }
        }
    }

    @Test(arguments: [4, 6])
    func otherLevelChangesRampTheResidualAndStemsTogether(sourceCount: Int) throws {
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer { graph.stop() }
        let fixture = try residualFixture(format: graph.format, sourceCount: sourceCount, constant: true)
        graph.setKaraoke(KaraokeSettings())
        scheduleOriginal(fixture.original, graph: graph)
        _ = scheduleStems(fixture.stems, graph: graph)
        try graph.start()
        let before = try samples(graph, frames: rate / 10)

        graph.setKaraoke(KaraokeSettings(other: 0))
        let ramp = try samples(graph, frames: rate / 20)
        let rampFrames = Int((Double(rate) * 0.03).rounded())
        for channel in 0..<2 {
            let initial = try #require(before[channel].last)
            let final = retainedSamples(fixture, levels: [1, 1, 0, 1, 1, 1], channel: channel)[0]
            #expect(abs(ramp[channel][0] - initial) < 1e-6)
            #expect(
                abs(
                    ramp[channel][rampFrames / 2]
                        - (initial + (final - initial) * Float(rampFrames / 2) / Float(rampFrames))) < 2e-6)
            #expect(abs(ramp[channel][rampFrames] - final) < 1e-6)
            let largestStep = zip(ramp[channel], ramp[channel].dropFirst()).map { abs($1 - $0) }.max() ?? 0
            #expect(largestStep < abs(final - initial) / Float(rampFrames) + 2e-6)
        }

        graph.setKaraoke(nil)
        let restored = try samples(graph, frames: rate / 20)
        for channel in 0..<2 {
            let initial = try #require(ramp[channel].last)
            let final = try #require(before[channel].last)
            #expect(abs(restored[channel][0] - initial) < 1e-6)
            #expect(abs(restored[channel][rampFrames] - final) < 1e-6)
            let largestStep = zip(restored[channel], restored[channel].dropFirst()).map { abs($1 - $0) }.max() ?? 0
            #expect(largestStep < 2 * abs(final - initial) / Float(rampFrames) + 2e-6)
        }
    }

    @Test(arguments: [4, 6])
    func residualControlJoinsOnTheSameSamplesAsTheStemFade(sourceCount: Int) throws {
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer { graph.stop() }
        let fixture = try residualFixture(format: graph.format, sourceCount: sourceCount)
        graph.setKaraoke(KaraokeSettings(vocals: 0, drums: 1, bass: 0.25, other: 0.5, guitar: 0.75, piano: 0.25))
        scheduleOriginal(fixture.original, graph: graph)
        try graph.start()
        let before = try samples(graph, frames: rate / 5)
        let original = try #require(fixture.original.floatChannelData)
        for channel in 0..<2 {
            #expect(before[channel].enumerated().allSatisfy { abs($0.element - original[channel][$0.offset]) < 1e-6 })
        }

        let start = Int(graph.frame)
        let notBefore = graph.frame + Int64(rate / 20)
        let split = Int(notBefore) + rate / 50
        let head = KaraokeStemBuffers(
            offset: 0,
            buffers: try fixture.stems.buffers.map {
                try engineBufferSlice($0, offset: 0, count: AVAudioFrameCount(split))
            })
        let tail = try fixture.stems.slice(discarding: split, fadeInFrames: 0)
        let schedule = KaraokeStemSchedule(fadesIn: true, continuingThrough: nil)
        let coverage = KaraokeScheduledStems()
        graph.scheduleStems(head, on: 0, songStart: 0, notBefore: notBefore, schedule: schedule, coverage: coverage) {
            _ in
        }
        graph.scheduleStems(tail, on: 0, songStart: 0, notBefore: notBefore, schedule: schedule, coverage: coverage) {
            _ in
        }
        let first = try #require(schedule.firstFrame)
        #expect(schedule.fadeStart == first)
        let output = try samples(graph, frames: rate / 5)
        for channel in 0..<2 {
            let retained = retainedSamples(fixture, levels: [1, 0.25, 0.5, 0, 0.75, 0.25], channel: channel)
            let worst =
                output[channel].enumerated().map { (index: Int, sample: Float) -> Float in
                    let frame = start + index
                    let fade = min(1, max(0, Float(frame - Int(first)) / Float(rate / 10)))
                    let source: Float = original[channel][frame]
                    let correction: Float = fade * (retained[frame] - source)
                    return abs(sample - (source + correction))
                }.max() ?? 0
            #expect(worst < 2e-6)
        }
    }

    @Test(arguments: [4, 6])
    func delayedActivationFadesTheResidualAndAlreadyScheduledStemsTogether(sourceCount: Int) throws {
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer { graph.stop() }
        let fixture = try residualFixture(format: graph.format, sourceCount: sourceCount)
        scheduleOriginal(fixture.original, graph: graph)
        _ = scheduleStems(fixture.stems, graph: graph)
        try graph.start()
        _ = try samples(graph, frames: rate / 5)
        let start = Int(graph.frame)
        graph.setKaraoke(KaraokeSettings(vocals: 0, drums: 1, bass: 0.25, other: 0.5, guitar: 0.75, piano: 0.25))
        let output = try samples(graph, frames: rate / 5)
        let original = try #require(fixture.original.floatChannelData)
        for channel in 0..<2 {
            let retained = retainedSamples(fixture, levels: [1, 0.25, 0.5, 0, 0.75, 0.25], channel: channel)
            let worst =
                output[channel].enumerated().map { (index: Int, sample: Float) -> Float in
                    let frame = start + index
                    let fade = min(1, max(0, Float(index - rate / 20) / Float(rate / 10)))
                    let source: Float = original[channel][frame]
                    let correction: Float = fade * (retained[frame] - source)
                    return abs(sample - (source + correction))
                }.max() ?? 0
            #expect(worst < 2e-6)
        }
    }

    @Test(arguments: [false, true])
    func heldActivationDoesNotLeakResidualOnResumeOrAfterFlush(flush: Bool) throws {
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer { graph.stop() }
        let fixture = try residualFixture(format: graph.format, sourceCount: 6, constant: true)
        scheduleOriginal(fixture.original, graph: graph)
        _ = scheduleStems(fixture.stems, graph: graph)
        graph.setKaraoke(flush ? KaraokeSettings() : nil)
        try graph.start()
        _ = try samples(graph, frames: rate / 5)
        if !flush { graph.pause() }
        graph.setKaraoke(KaraokeSettings(vocals: 0, drums: 0, bass: 0, other: 0, guitar: 0, piano: 0))
        if flush {
            // Flush must discard unfinished level ramps before a sought song's first sample.
            graph.flush()
            scheduleOriginal(fixture.original, graph: graph)
            _ = scheduleStems(fixture.stems, graph: graph)
        }
        try graph.start()
        let output = try samples(graph, frames: rate / 10)
        #expect(output.allSatisfy { $0.allSatisfy { abs($0) < 1e-6 } })
    }

    @Test(arguments: [44_100.0, 48_000.0])
    func aKnownVocalToneFallsBelowMinusSixtyDecibels(sampleRate: Double) async throws {
        let audio = player(signal: .sine(frequency: 997, amplitude: 0.2), sampleRate: sampleRate)
        defer { audio.stop() }
        audio.useKaraokeSeparator(stemStreamIdentity)
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(), next: nil)
        try await audio.prepareKaraokeForRendering()
        let rendered = try samples(audio, frames: Int(sampleRate))
        #expect(rms(Array(rendered[(Int(sampleRate) / 10)...])) / (0.2 / sqrt(2)) < 0.001)
    }

    @Test func enablingMidSongLeavesFiftyMillisecondsBeforeCancellation() async throws {
        let audio = player(signal: .constant(0.25))
        defer { audio.stop() }
        audio.useKaraokeSeparator(stemStreamIdentity)
        audio.load(track(), next: nil)
        try await audio.prepareForRendering()
        _ = try samples(audio, frames: rate / 2)
        let frame = Int64(rate / 2)
        let timeline = audio.timingAnchor.timelineID
        audio.karaoke = KaraokeSettings(vocals: 0)
        try await audio.prepareKaraokeForRendering()
        let first = try #require(audio.karaokeScheduledRanges.first)
        #expect(first.lowerBound >= frame + Int64((Double(rate) * 0.05).rounded(.up)))
        #expect(audio.timingAnchor.timelineID == timeline)
        #expect(audio.status == .playing)
        let rendered = try samples(audio, frames: rate / 4)
        #expect(rendered[..<(rate / 20)].allSatisfy { abs($0 - 0.25) < 1e-6 })
        #expect(rms(Array(rendered[(rate / 5)...])) / 0.25 < 0.001)
    }

    /// iOS refuses GPU work in the background; that split failing turned karaoke off with "!".
    @Test func aSplitThatFailsInTheBackgroundWaitsForTheForegroundInsteadOfFailing() async throws {
        let failing = Mutex(true)
        let audio = player(signal: .constant(0.25))
        defer { audio.stop() }
        audio.useKaraokeSeparator { samples in
            if failing.withLock({ $0 }) { throw StemSeparationError.invalidLength }
            return try await stemStreamIdentity(samples)
        }
        audio.setInBackground(true)
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(), next: nil)
        try await audio.prepareKaraokeForRendering()
        #expect(audio.karaokeModelState == .ready)

        failing.withLock { $0 = false }
        audio.setInBackground(false)
        try await audio.prepareKaraokeForRendering()
        #expect(audio.karaokeModelState == .ready)
        let output = try samples(audio, frames: rate / 2)
        #expect(rms(Array(output[(rate / 4)...])) / 0.25 < 0.001)
    }

    @Test func aSplitThatFailsInTheForegroundStillTurnsKaraokeOff() async throws {
        let audio = player(signal: .constant(0.25))
        defer { audio.stop() }
        audio.useKaraokeSeparator { _ in throw StemSeparationError.invalidLength }
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(), next: nil)
        try await audio.prepareKaraokeForRendering()
        #expect(audio.karaokeModelState == .failed)
    }

    @Test func seekDiscardsAnInflightSegmentAndRestartsAtTheTarget() async throws {
        let gate = KaraokeSeparationGate()
        let audio = player(signal: .ramp)
        defer { audio.stop() }
        audio.useKaraokeSeparator { try await gate.separate($0) }
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(), next: nil)
        try await audio.prepareForRendering()
        await gate.waitForFirstSegment()
        audio.seek(to: 3)
        await gate.releaseFirstSegment()
        try await audio.prepareKaraokeForRendering()
        let beginnings = await gate.beginnings
        try #require(beginnings.count >= 2)
        #expect(beginnings[0] == 0)
        #expect(abs(beginnings[1] - Float(3 * rate) / 1_000_000 * 2) < 1e-6)
        #expect(audio.position == 3)
        let output = try samples(audio, frames: rate / 4)
        #expect(rms(Array(output[(rate / 10)...])) < 1e-6)
    }

    @Test func seekingIntoFreshAndCachedStemsCancelsFromTheFirstFrame() async throws {
        let gate = KaraokeSeparationGate()
        let audio = player(signal: .sine(frequency: 997, amplitude: 0.2))
        defer { audio.stop() }
        audio.useKaraokeSeparator { try await gate.separate($0) }
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(), next: nil)
        try await audio.prepareForRendering()
        await gate.waitForFirstSegment()

        audio.seek(to: 12)
        await gate.releaseFirstSegment()
        try await audio.prepareKaraokeForRendering()
        let freshStart = try #require(audio.karaokeScheduledRanges.first)
        #expect(freshStart.lowerBound == 0)
        let fresh = try samples(audio, frames: rate)
        #expect(fresh.allSatisfy { abs($0) < 0.2 * 0.001 })
        #expect(rms(fresh) / (0.2 / sqrt(2)) < 0.001)
        let separated = await gate.beginnings.count

        audio.karaoke = KaraokeSettings(vocals: 1)
        _ = try samples(audio, frames: rate / 20)
        audio.karaoke = KaraokeSettings(vocals: 0)
        // Seek before the new level ramp renders, into the middle of a cached segment.
        audio.seek(to: 12.25)
        try await audio.prepareKaraokeForRendering()
        let separationsAfterSeek = await gate.beginnings.count
        #expect(separationsAfterSeek == separated)
        let ranges = audio.karaokeScheduledRanges.sorted { $0.lowerBound < $1.lowerBound }
        let first = try #require(ranges.first)
        let last = try #require(ranges.last)
        #expect(first.lowerBound == 0)
        #expect(last.upperBound == Int64((20 - 12.25) * Double(rate)))
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        let cached = try samples(audio, frames: 7 * rate)
        #expect(cached.allSatisfy { abs($0) < 0.2 * 0.001 })
        #expect(rms(cached) / (0.2 / sqrt(2)) < 0.001)
    }

    @Test func aChangedRecordingIsSplitAnew() async throws {
        let separations = Mutex(0)
        let audio = player(signal: .sine(frequency: 997, amplitude: 0.2))
        defer { audio.stop() }
        audio.useKaraokeSeparator {
            separations.withLock { $0 += 1 }
            return try await stemStreamIdentity($0)
        }
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(), next: nil)
        try await audio.prepareKaraokeForRendering()
        let once = separations.withLock { $0 }
        try #require(once > 0)

        audio.seek(to: 0)
        try await audio.prepareKaraokeForRendering()
        #expect(separations.withLock { $0 } == once)

        audio.recordingChanged(ofTrackID: track().id)
        audio.seek(to: 0)
        try await audio.prepareKaraokeForRendering()
        #expect(separations.withLock { $0 } > once)
    }

    @Test func reenablingKeepsAlreadyQueuedStemsBehindTheActivationLead() async throws {
        let audio = player(signal: .constant(0.25))
        defer { audio.stop() }
        audio.useKaraokeSeparator(stemStreamIdentity)
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(), next: nil)
        try await audio.prepareKaraokeForRendering()
        _ = try samples(audio, frames: rate / 5)
        audio.karaoke = nil
        _ = try samples(audio, frames: rate / 10)
        audio.karaoke = KaraokeSettings(vocals: 0)
        try await audio.prepareKaraokeForRendering()
        let output = try samples(audio, frames: rate / 5)
        #expect(output[..<(rate / 20)].allSatisfy { abs($0 - 0.25) < 1e-6 })
        #expect(rms(Array(output[(rate * 18 / 100)...])) < 1e-6)
        #expect(audio.status == .playing)
    }

    @Test(arguments: [44_100.0, 48_000.0])
    func cancellingPendingSchedulesReplaysTheirStemsFromTheCache(sampleRate: Double) async throws {
        let queue = KaraokeSchedulingQueue()
        let separations = Mutex(0)
        let audio = player(signal: .sine(frequency: 997, amplitude: 0.2), sampleRate: sampleRate)
        defer {
            audio.stop()
            queue.runAll()
        }
        audio.makeGraph = { rendering in
            let graph = try AudioGraph(rendering: rendering, includesStems: true)
            graph.enqueueStemOperation = queue.enqueue
            return graph
        }
        audio.useKaraokeSeparator {
            separations.withLock { $0 += 1 }
            return try await stemStreamIdentity($0)
        }
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(), next: nil)
        try await audio.prepareKaraokeForRendering()
        try #require(queue.pendingCount > 1)
        #expect(audio.karaokeScheduledRanges.isEmpty)
        let separated = separations.withLock { $0 }

        audio.karaoke = nil
        audio.karaoke = KaraokeSettings(vocals: 0)
        queue.runAll()
        try await audio.prepareKaraokeForRendering()
        try await confirmSchedule(of: audio, through: Int64(20 * sampleRate), running: queue)

        #expect(separations.withLock { $0 } == separated)
        let ranges = audio.karaokeScheduledRanges.sorted { $0.lowerBound < $1.lowerBound }
        let first = try #require(ranges.first)
        let last = try #require(ranges.last)
        #expect(first.lowerBound == 0)
        #expect(last.upperBound == Int64(20 * sampleRate))
        let output = try samples(audio, frames: Int(20 * sampleRate))
        #expect(
            rms(Array(output[(Int(sampleRate) / 10)..<(output.count - Int(sampleRate) / 10)])) / (0.2 / sqrt(2)) < 0.001
        )
    }

    /// Runs what the players were asked for until the main actor has heard of all of it, which takes a slow Mac longer.
    private func confirmSchedule(
        of audio: AudioPlayer, through end: Int64, running queue: KaraokeSchedulingQueue
    ) async throws {
        for _ in 0..<2_000 where (audio.karaokeScheduledRanges.map(\.upperBound).max() ?? 0) < end {
            queue.runAll()
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    @Test func cancellingBeforeAConfirmationArrivesNeverSchedulesTheSameStemsTwice() async throws {
        let queue = KaraokeSchedulingQueue()
        let audio = player(signal: .constant(0.25))
        defer {
            audio.stop()
            queue.runAll()
        }
        audio.makeGraph = { rendering in
            let graph = try AudioGraph(rendering: rendering, includesStems: true)
            graph.enqueueStemOperation = queue.enqueue
            return graph
        }
        audio.useKaraokeSeparator(stemStreamIdentity)
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(), next: nil)
        try await audio.prepareKaraokeForRendering()
        let scheduled = queue.runNext()
        try #require(scheduled)
        // The first operation reached the players, but its main-actor confirmation has not run yet.
        #expect(audio.karaokeScheduledRanges.isEmpty)
        audio.karaoke = nil
        audio.karaoke = KaraokeSettings(vocals: 0)
        queue.runAll()
        try await audio.prepareKaraokeForRendering()
        try await confirmSchedule(of: audio, through: Int64(20 * rate), running: queue)

        let ranges = audio.karaokeScheduledRanges.sorted { $0.lowerBound < $1.lowerBound }
        let first = try #require(ranges.first)
        let last = try #require(ranges.last)
        #expect(first.lowerBound == 0)
        #expect(last.upperBound == Int64(20 * rate))
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        let output = try samples(audio, frames: 20 * rate)
        #expect(output[(rate / 10)...].allSatisfy { abs($0) < 1e-6 })
    }

    @Test func aSeparatorSwapKeepsConfirmedStemsAndReplacesCancelledReservations() async throws {
        let queue = KaraokeSchedulingQueue()
        let karaoke = KaraokePlayback()
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer {
            karaoke.cancelStreams()
            graph.stop()
            queue.runAll()
        }
        graph.enqueueStemOperation = queue.enqueue
        let song = try song(for: graph)
        let separations = Mutex(0)
        karaoke.useSeparator {
            separations.withLock { $0 += 1 }
            return try await stemStreamIdentity($0)
        }
        karaoke.setEnabled(true)
        karaoke.feed(song, graph: graph, at: 0)
        await karaoke.settle()
        try #require(queue.pendingCount > 1)
        let scheduled = queue.runNext()
        try #require(scheduled)
        let separated = separations.withLock { $0 }

        karaoke.swapSeparator({ _ in throw StemSeparationError.invalidLength }, onCPU: true)
        karaoke.feed(song, graph: graph, at: 0)
        let held = karaoke.holdsStart(song, graph: graph, at: Int64(7 * rate))
        #expect(held)
        queue.runAll()
        await karaoke.settle()
        let resumed = karaoke.holdsStart(song, graph: graph, at: Int64(7 * rate))
        #expect(!resumed)
        #expect(karaoke.splitsOnCPU)
        #expect(karaoke.state == .ready)
        #expect(separations.withLock { $0 } == separated)
        let ranges = karaoke.scheduledRanges.sorted { $0.lowerBound < $1.lowerBound }
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
    }

    @Test func aBackgroundFailureWithNoSwapStillHoldsUntilTheForeground() async throws {
        let karaoke = KaraokePlayback()
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer {
            karaoke.cancelStreams()
            graph.stop()
        }
        let song = try song(for: graph)
        let failing = Mutex(true)
        karaoke.useSeparator {
            if failing.withLock({ $0 }) { throw StemSeparationError.invalidLength }
            return try await stemStreamIdentity($0)
        }
        karaoke.setEnabled(true)
        karaoke.setInBackground(true)
        karaoke.feed(song, graph: graph, at: 0)
        await karaoke.settle()
        #expect(karaoke.unitsTask == nil)
        #expect(karaoke.waitsForForeground)
        #expect(karaoke.state == .ready)
        let held = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(held)

        failing.withLock { $0 = false }
        karaoke.setInBackground(false)
        karaoke.feed(song, graph: graph, at: 0)
        await karaoke.settle()
        let resumed = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(!resumed)
    }

    @Test(arguments: [false, true])
    func aCPUSeparatorThatCannotLoadTurnsKaraokeOff(hasScheduledStems: Bool) async throws {
        let loads = KaraokeSeparatorLoadGate()
        let audio = player(signal: .constant(0.25))
        defer { audio.stop() }
        audio.setKaraokeModel(at: URL(filePath: "/unused models/main.mlmodelc"))
        audio.useKaraokeSeparator {
            guard hasScheduledStems else { throw StemSeparationError.invalidLength }
            return try await stemStreamIdentity($0)
        }
        audio.karaokePlayback.loadSeparation = { try await loads.load($0, vocalsURL: $1, units: $2) }
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.setInBackground(true)
        let loading = try #require(audio.karaokePlayback.unitsTask)
        audio.load(track(), next: nil)
        try await audio.prepareKaraokeForRendering()
        #expect(audio.karaokeModelState == .ready)
        await loads.finish(0, succeeds: false)
        await loading.value

        #expect(audio.karaokePlayback.unitsTask == nil)
        #expect(audio.karaokeModelState == .failed)
        #expect(!audio.karaokeIsHolding)
        let output = try samples(audio, frames: rate / 2)
        #expect(output[(rate / 4)...].allSatisfy { abs($0 - 0.25) < 1e-6 })
    }

    @Test(arguments: [true, false])
    func aFailedCPULoadRestoresTheRetainedGPUSeparatorInTheForeground(remainsEnabled: Bool) async throws {
        let loads = KaraokeSeparatorLoadGate()
        let karaoke = KaraokePlayback()
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer {
            karaoke.onReady = nil
            karaoke.setEnabled(false)
            graph.stop()
        }
        let song = try song(for: graph)
        let separations = Mutex(0)
        karaoke.configure(url: URL(filePath: "/unused models/main.mlmodelc"), computeUnits: .cpuAndGPU)
        karaoke.useSeparator {
            separations.withLock { $0 += 1 }
            return try await stemStreamIdentity($0)
        }
        karaoke.loadSeparation = { try await loads.load($0, vocalsURL: $1, units: $2) }
        karaoke.setEnabled(true)
        karaoke.setInBackground(true)
        let loading = try #require(karaoke.unitsTask)
        await loads.finish(0, succeeds: false)
        await loading.value
        #expect(karaoke.state == .failed)
        #expect(!karaoke.splitsOnCPU)
        let failed = karaoke.holdsStart(song, graph: graph, at: 0)
        #expect(!failed)

        if !remainsEnabled { karaoke.setEnabled(false) }
        karaoke.onReady = { [weak karaoke, weak song, weak graph] in
            guard let karaoke, let song, let graph else { return }
            karaoke.feed(song, graph: graph, at: 0)
            _ = karaoke.holdsStart(song, graph: graph, at: 0)
        }
        karaoke.setInBackground(false)
        #expect(karaoke.state == .ready)
        #expect(karaoke.unitsTask == nil)
        #expect(karaoke.isHolding == remainsEnabled)
        await karaoke.settle()
        #expect(!karaoke.isHolding)
        #expect((separations.withLock { $0 } > 0) == remainsEnabled)
    }

    @Test func aHeldSongResumesWhenTheCPUSeparatorBecomesAvailable() async throws {
        let loads = KaraokeSeparatorLoadGate()
        let karaoke = KaraokePlayback()
        let graph = try AudioGraph(rendering: .offline(sampleRate: Double(rate)), includesStems: true)
        defer {
            karaoke.onReady = nil
            karaoke.cancelStreams()
            graph.stop()
        }
        let song = try song(for: graph)
        karaoke.configure(
            url: URL(filePath: "/unused models/main.mlmodelc"),
            vocalsURL: URL(filePath: "/unused models/vocals.mlmodelc"), computeUnits: .cpuAndGPU
        )
        karaoke.useSeparator { _ in throw StemSeparationError.invalidLength }
        karaoke.loadSeparation = { try await loads.load($0, vocalsURL: $1, units: $2) }
        karaoke.setEnabled(true)
        karaoke.setInBackground(true)
        let loading = try #require(karaoke.unitsTask)
        karaoke.onReady = { [weak karaoke, weak song, weak graph] in
            guard let karaoke, let song, let graph else { return }
            karaoke.feed(song, graph: graph, at: 0)
            _ = karaoke.holdsStart(song, graph: graph, at: 0)
        }
        karaoke.feed(song, graph: graph, at: 0)
        await karaoke.settle()
        #expect(karaoke.isHolding)
        #expect(karaoke.waitsForForeground)
        #expect(karaoke.state == .ready)
        await loads.waitForLoads(1)
        let request = await loads.requests[0]
        #expect(request.units == .cpuOnly)
        #expect(request.vocalsURL == nil)

        await loads.finish(0)
        await loading.value
        await karaoke.settle()
        #expect(karaoke.unitsTask == nil)
        #expect(karaoke.splitsOnCPU)
        #expect(!karaoke.waitsForForeground)
        #expect(!karaoke.isHolding)
    }

    @Test func anOldSeparatorLoadCannotClearItsReplacement() async throws {
        let loads = KaraokeSeparatorLoadGate()
        let karaoke = KaraokePlayback()
        defer { karaoke.setEnabled(false) }
        karaoke.configure(url: URL(filePath: "/unused models/main.mlmodelc"), computeUnits: .cpuAndGPU)
        karaoke.useSeparator(stemStreamIdentity)
        karaoke.loadSeparation = { try await loads.load($0, vocalsURL: $1, units: $2) }
        karaoke.setEnabled(true)
        karaoke.setInBackground(true)
        let first = try #require(karaoke.unitsTask)
        await loads.waitForLoads(1)
        karaoke.setInBackground(false)
        karaoke.setInBackground(true)
        let replacement = try #require(karaoke.unitsTask)
        await loads.waitForLoads(2)

        await loads.finish(0, succeeds: false)
        await first.value
        #expect(karaoke.unitsTask != nil)
        #expect(karaoke.state == .ready)
        await loads.finish(1)
        await replacement.value
        #expect(karaoke.unitsTask == nil)
        #expect(karaoke.splitsOnCPU)

        karaoke.setInBackground(false)
        let foreground = try #require(karaoke.unitsTask)
        await loads.waitForLoads(3)
        await loads.finish(2, succeeds: false)
        await foreground.value
        #expect(karaoke.unitsTask == nil)
        #expect(karaoke.splitsOnCPU)
        #expect(karaoke.state == .ready)

        karaoke.setInBackground(true)
        karaoke.setInBackground(false)
        let cancelled = try #require(karaoke.unitsTask)
        await loads.waitForLoads(4)
        karaoke.setEnabled(false)
        await loads.finish(3)
        await cancelled.value
        #expect(karaoke.unitsTask == nil)
        karaoke.setEnabled(true)
        let resumed = try #require(karaoke.unitsTask)
        await loads.waitForLoads(5)
        await loads.finish(4)
        await resumed.value
        #expect(karaoke.unitsTask == nil)
        #expect(!karaoke.splitsOnCPU)
    }

    @Test func feederReadsTheWholeSongAheadWithKaraokeWithoutReopening() async throws {
        let opened = Mutex<[String: EngineTestPCMSource]>([:])
        let factory = PCMSourceFactory { source, start in
            guard case .file(let url, _, _) = source else { throw EngineTestSourceError.reading }
            let source = EngineTestPCMSource(specification: .init(frames: 20 * 44_100, signal: .constant(0.1)))
            try source.seek(to: Int64((start * 44_100).rounded()))
            opened.withLock { $0[url.lastPathComponent] = source }
            return source
        }
        let audio = AudioPlayer(
            resolver: EngineTestResolver(), sources: factory, rendering: .offline(sampleRate: Double(rate)))
        defer { audio.stop() }
        audio.load(track(), next: track(id: "next"), autoplay: false)
        try await audio.prepareForRendering()
        let source = try #require(opened.withLock { $0["song"] })
        let next = try #require(opened.withLock { $0["next"] })
        #expect(source.position >= Int64(6 * rate))
        #expect(source.position < Int64(6 * rate + 16_384))
        #expect(next.position >= Int64(6 * rate))
        #expect(next.position < Int64(6 * rate + 16_384))
        audio.karaoke = KaraokeSettings(vocals: 0)
        // With karaoke on the song decodes to its end (up to four minutes ahead), so it can be split early.
        #expect(source.position == Int64(20 * rate))
        // The preload covers a full 7.8 s Demucs segment.
        #expect(next.position >= Int64(9 * rate))
        #expect(next.position < Int64(9 * rate + 16_384))
        let retained = opened.withLock { $0["song"] }
        #expect(retained === source)
    }

    @Test(arguments: [0.0, 1.0])
    func preloadedSongsKeepTheirCancellationThroughGaplessAndCrossfade(overlap: Double) async throws {
        var settings = PlaybackSettings()
        settings.normalization = .off
        settings.crossfadeSeconds = overlap
        let sources = engineTestSources([
            "first": .init(frames: 4 * 44_100, signal: .sine(frequency: 440, amplitude: 0.2)),
            "second": .init(frames: 4 * 44_100, signal: .sine(frequency: 880, amplitude: 0.2)),
        ])
        let audio = AudioPlayer(
            resolver: EngineTestResolver(), settings: settings, sources: sources,
            rendering: .offline(sampleRate: Double(rate)))
        defer { audio.stop() }
        audio.useKaraokeSeparator(stemStreamIdentity)
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(id: "first", seconds: 4), next: track(id: "second", seconds: 4))
        try await audio.prepareKaraokeForRendering()
        let output = try samples(audio, frames: 7 * rate)
        #expect(rms(Array(output[(rate / 10)...])) < 1e-6)
    }

    @Test func skippingToAPreparedSongCancelsFromItsFirstFrameWithoutSeparatingAgain() async throws {
        var settings = PlaybackSettings()
        settings.normalization = .off
        let separations = Mutex(0)
        let sources = engineTestSources([
            "first": .init(frames: 4 * 44_100, signal: .sine(frequency: 440, amplitude: 0.2)),
            "second": .init(frames: 4 * 44_100, signal: .sine(frequency: 997, amplitude: 0.2)),
        ])
        let audio = AudioPlayer(
            resolver: EngineTestResolver(), settings: settings, sources: sources,
            rendering: .offline(sampleRate: Double(rate)))
        defer { audio.stop() }
        audio.useKaraokeSeparator {
            separations.withLock { $0 += 1 }
            return try await stemStreamIdentity($0)
        }
        audio.karaoke = KaraokeSettings(vocals: 0)
        audio.load(track(id: "first", seconds: 4), next: track(id: "second", seconds: 4))
        try await audio.prepareKaraokeForRendering()
        let prepared = separations.withLock { $0 }
        _ = try samples(audio, frames: rate / 5)

        audio.skipToNext()
        try await audio.prepareKaraokeForRendering()
        #expect(audio.currentTrack?.id == "second")
        #expect(audio.status == .playing)
        #expect(separations.withLock { $0 } == prepared)
        let output = try samples(audio, frames: rate)
        #expect(output.allSatisfy { abs($0) < 1e-6 })
    }

    private func track(id: String = "song", seconds: TimeInterval = 20) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Fixture", duration: seconds)
    }

    private struct ResidualFixture {
        let original: AVAudioPCMBuffer
        let stems: KaraokeStemBuffers
        let mix: StemMix
        let residual: StereoStem
    }

    private func residualFixture(
        format: AVAudioFormat, sourceCount: Int, constant: Bool = false
    ) throws -> ResidualFixture {
        let count = Int(format.sampleRate)
        func tone(frequency: Double, amplitude: Float, channel: Int) -> [Float] {
            (0..<count).map { frame in
                constant
                    ? amplitude
                    : amplitude
                        * Float(cos(2 * .pi * frequency * Double(frame) / format.sampleRate + Double(channel) * 0.3))
            }
        }
        let sources = (0..<sourceCount).map { source in
            StereoStem(
                left: tone(frequency: Double((source + 1) * 110), amplitude: 0.02 * Float(source + 1), channel: 0),
                right: tone(frequency: Double((source + 1) * 110), amplitude: 0.02 * Float(source + 1), channel: 1)
            )
        }
        let residual = StereoStem(
            left: tone(frequency: 997, amplitude: 0.07, channel: 0),
            right: tone(frequency: 997, amplitude: 0.07, channel: 1))
        let original = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
        original.frameLength = original.frameCapacity
        let data = try #require(original.floatChannelData)
        for frame in 0..<count {
            data[0][frame] = sources.reduce(residual.left[frame]) { $0 + $1.left[frame] }
            data[1][frame] = sources.reduce(residual.right[frame]) { $0 + $1.right[frame] }
        }
        let mix = StemMix(sources: sources)
        let output = StemStreamOutput(offset: 0, mix: mix, timing: StemSegmentTiming(segmentIndex: 0, seconds: 0))
        return ResidualFixture(
            original: original, stems: try KaraokeStemBuffers(output: output, format: format), mix: mix,
            residual: residual)
    }

    private func retainedSamples(_ fixture: ResidualFixture, levels: [Float], channel: Int) -> [Float] {
        let residual = channel == 0 ? fixture.residual.left : fixture.residual.right
        return residual.indices.map { frame in
            fixture.mix.sources.enumerated().reduce(levels[2] * residual[frame]) { sum, source in
                sum + levels[source.offset] * (channel == 0 ? source.element.left[frame] : source.element.right[frame])
            }
        }
    }

    private func scheduleOriginal(_ buffer: AVAudioPCMBuffer, graph: AudioGraph, deck: Int = 0) {
        let feeder = EngineFeeder(
            stream: .file(url: URL(filePath: "/unused karaoke/song"), headers: [:], container: "pcm"),
            startTime: 0, format: graph.format, factory: engineTestSources([:]), offline: true
        )
        graph.schedule(buffer, on: deck, at: 0, feeder: feeder)
    }

    private func scheduleStems(
        _ stems: KaraokeStemBuffers, graph: AudioGraph, deck: Int = 0,
        notBefore: AVAudioFramePosition = 0, fadesIn: Bool = false
    ) -> KaraokeStemSchedule {
        let schedule = KaraokeStemSchedule(fadesIn: fadesIn, continuingThrough: nil)
        graph.scheduleStems(
            stems, on: deck, songStart: 0, notBefore: notBefore, schedule: schedule, coverage: KaraokeScheduledStems()
        ) { _ in }
        return schedule
    }

    private func samples(_ graph: AudioGraph, frames: Int) throws -> [[Float]] {
        // The player nodes take in what was scheduled a moment later, on a thread of their own. Playback schedules well
        // ahead of the sound; rendered at once and faster than real time, a node's pieces can be missed for good.
        Thread.sleep(forTimeInterval: 0.05)
        var result: [[Float]] = [[], []]
        while result[0].count < frames {
            let buffer = try graph.render(frames: AVAudioFrameCount(min(4_096, frames - result[0].count)))
            let data = try #require(buffer.floatChannelData)
            for channel in 0..<2 {
                result[channel].append(
                    contentsOf: UnsafeBufferPointer(start: data[channel], count: Int(buffer.frameLength)))
            }
        }
        return result
    }

    private func song(
        for graph: AudioGraph, seconds: TimeInterval = 20, startAt: TimeInterval = 0,
        availableSeconds: TimeInterval? = nil
    ) throws -> EngineSong {
        let song = EngineSong(track: track(seconds: seconds), startAt: startAt)
        song.startFrame = 0
        let available = min(seconds - startAt, availableSeconds ?? seconds)
        let frames = AVAudioFrameCount((available * graph.format.sampleRate).rounded())
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: graph.format, frameCapacity: frames))
        buffer.frameLength = buffer.frameCapacity
        let channels = try #require(buffer.floatChannelData)
        for channel in 0..<2 { channels[channel].initialize(repeating: 0.5, count: Int(buffer.frameLength)) }
        song.chunks = [EnginePCMChunk(offset: 0, buffer: buffer)]
        song.snapshot.generated = Int64(buffer.frameLength)
        song.snapshot.ended = available >= seconds - startAt
        return song
    }

    private func player(signal: EngineTestSourceSpec.Signal, sampleRate: Double = 44_100) -> AudioPlayer {
        var settings = PlaybackSettings()
        settings.normalization = .off
        return AudioPlayer(
            resolver: EngineTestResolver(), settings: settings,
            sources: engineTestSources(["song": .init(frames: 20 * 44_100, signal: signal)]),
            rendering: .offline(sampleRate: sampleRate)
        )
    }

    private func samples(_ audio: AudioPlayer, frames: Int) throws -> [Float] {
        let buffer = try audio.render(frames: AVAudioFrameCount(frames))
        let channels = try #require(buffer.floatChannelData)
        return Array(UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength)))
    }

    private func rms(_ samples: [Float]) -> Double {
        sqrt(samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count))
    }

    /// After an install the GPU's first prediction compiles its shaders for most of a minute; the CPU splits meanwhile.
    @Test func aSlowFirstGPUPredictionSplitsOnTheCPUMeanwhile() async throws {
        let loads = KaraokeSeparatorLoadGate()
        let gpu = KaraokeOpenGate()
        let karaoke = KaraokePlayback()
        defer { karaoke.setEnabled(false) }
        karaoke.standInDelay = .zero
        karaoke.loadSeparation = { try await loads.load($0, vocalsURL: $1, units: $2) }
        karaoke.warmSeparation = { _, _, _, predicting in
            await predicting(true)
            await gpu.wait()
            await predicting(false)
            return stemStreamIdentity
        }
        karaoke.configure(
            url: URL(filePath: "/unused models/main.mlmodelc"),
            vocalsURL: URL(filePath: "/unused models/vocals.mlmodelc"), computeUnits: .cpuAndGPU
        )
        karaoke.setEnabled(true)
        #expect(karaoke.state == .loading)
        await loads.waitForLoads(1)
        let request = await loads.requests[0]
        #expect(request.units == .cpuOnly)
        #expect(request.vocalsURL == nil)
        let standIn = try #require(karaoke.standInTask)
        await loads.finish(0)
        await standIn.value
        #expect(karaoke.state == .ready)
        #expect(karaoke.splitsOnCPU)

        // The app going to the background and back meanwhile loads nothing more: the GPU load is still running.
        karaoke.setInBackground(true)
        karaoke.setInBackground(false)
        #expect(karaoke.unitsTask == nil)

        let warming = try #require(karaoke.modelTask)
        await gpu.open()
        await warming.value
        #expect(karaoke.state == .ready)
        #expect(!karaoke.splitsOnCPU)
        #expect(karaoke.modelTask == nil)
        #expect(karaoke.unitsTask == nil)
        #expect(await loads.requests.count == 1)
    }

    @Test func aQuickFirstGPUPredictionLoadsNothingOnTheCPU() async throws {
        let loads = KaraokeSeparatorLoadGate()
        let karaoke = KaraokePlayback()
        defer { karaoke.setEnabled(false) }
        karaoke.loadSeparation = { try await loads.load($0, vocalsURL: $1, units: $2) }
        karaoke.warmSeparation = { _, _, _, predicting in
            await predicting(true)
            await predicting(false)
            return stemStreamIdentity
        }
        karaoke.configure(url: URL(filePath: "/unused models/main.mlmodelc"), computeUnits: .cpuAndGPU)
        karaoke.setEnabled(true)
        let warming = try #require(karaoke.modelTask)
        await warming.value
        #expect(karaoke.state == .ready)
        #expect(!karaoke.splitsOnCPU)
        #expect(karaoke.standInTask == nil)
        #expect(await loads.requests.isEmpty)
    }

    @Test(arguments: [false, true])
    func aFailedGPULoadLeavesTheCPUStandInSplitting(failsBeforeTheStandInLoads: Bool) async throws {
        let loads = KaraokeSeparatorLoadGate()
        let gpu = KaraokeOpenGate()
        let karaoke = KaraokePlayback()
        defer { karaoke.setEnabled(false) }
        karaoke.standInDelay = .zero
        karaoke.loadSeparation = { try await loads.load($0, vocalsURL: $1, units: $2) }
        karaoke.warmSeparation = { _, _, _, predicting in
            await predicting(true)
            await gpu.wait()
            throw StemSeparationError.invalidLength
        }
        karaoke.configure(url: URL(filePath: "/unused models/main.mlmodelc"), computeUnits: .cpuAndGPU)
        karaoke.setEnabled(true)
        await loads.waitForLoads(1)
        let standIn = try #require(karaoke.standInTask)
        let warming = try #require(karaoke.modelTask)
        if failsBeforeTheStandInLoads {
            await gpu.open()
            await warming.value
            #expect(karaoke.state == .loading)
        }
        await loads.finish(0)
        await standIn.value
        if !failsBeforeTheStandInLoads {
            await gpu.open()
            await warming.value
        }
        #expect(karaoke.state == .ready)
        #expect(karaoke.splitsOnCPU)
        #expect(karaoke.modelTask == nil)
    }

    @Test func aFailedGPULoadAndStandInTurnKaraokeOff() async throws {
        let loads = KaraokeSeparatorLoadGate()
        let karaoke = KaraokePlayback()
        defer { karaoke.setEnabled(false) }
        karaoke.standInDelay = .zero
        karaoke.loadSeparation = { try await loads.load($0, vocalsURL: $1, units: $2) }
        let gpu = KaraokeOpenGate()
        karaoke.warmSeparation = { _, _, _, predicting in
            await predicting(true)
            await gpu.wait()
            throw StemSeparationError.invalidLength
        }
        karaoke.configure(url: URL(filePath: "/unused models/main.mlmodelc"), computeUnits: .cpuAndGPU)
        karaoke.setEnabled(true)
        await loads.waitForLoads(1)
        let standIn = try #require(karaoke.standInTask)
        let warming = try #require(karaoke.modelTask)
        await gpu.open()
        await warming.value
        await loads.finish(0, succeeds: false)
        await standIn.value
        #expect(karaoke.state == .failed)
    }
}

private final class KaraokeSchedulingQueue: Sendable {
    private let pending = Mutex<[@Sendable () -> Void]>([])

    var pendingCount: Int { pending.withLock { $0.count } }

    func enqueue(_ operation: @escaping @Sendable () -> Void) { pending.withLock { $0.append(operation) } }

    @discardableResult
    func runNext() -> Bool {
        let operation = pending.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        guard let operation else { return false }
        operation()
        return true
    }

    func runAll() { while runNext() {} }
}

private actor KaraokeSeparatorLoadGate {
    struct Request: Sendable {
        let vocalsURL: URL?
        let units: MLComputeUnits
    }

    private(set) var requests: [Request] = []
    private var pending: [Int: CheckedContinuation<StemSeparation, any Error>] = [:]
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func load(_ url: URL, vocalsURL: URL?, units: MLComputeUnits) async throws -> StemSeparation {
        try await withCheckedThrowingContinuation { continuation in
            let index = requests.count
            requests.append(Request(vocalsURL: vocalsURL, units: units))
            pending[index] = continuation
            let ready = waiters.filter { $0.count <= requests.count }
            waiters.removeAll { $0.count <= requests.count }
            for waiter in ready { waiter.continuation.resume() }
        }
    }

    func waitForLoads(_ count: Int) async {
        guard requests.count < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func finish(_ index: Int, succeeds: Bool = true) async {
        await waitForLoads(index + 1)
        let continuation = pending.removeValue(forKey: index)
        if succeeds {
            continuation?.resume(returning: stemStreamIdentity)
        } else {
            continuation?.resume(throwing: StemSeparationError.invalidLength)
        }
    }
}

private actor KaraokeSeparationGate {
    private(set) var beginnings: [Float] = []
    private var started: CheckedContinuation<Void, Never>?
    private var first: CheckedContinuation<Void, Never>?

    func separate(_ samples: StereoStem) async throws -> StemMix {
        beginnings.append(samples.left[0])
        if beginnings.count == 1 {
            await withCheckedContinuation { continuation in
                first = continuation
                started?.resume()
                started = nil
            }
        }
        return try await stemStreamIdentity(samples)
    }

    func waitForFirstSegment() async {
        guard beginnings.isEmpty else { return }
        await withCheckedContinuation { started = $0 }
    }

    func releaseFirstSegment() {
        first?.resume()
        first = nil
    }
}

private actor KaraokeOpenGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}
