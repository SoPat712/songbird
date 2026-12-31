import AVFAudio
import CoreML
import Foundation
import Observation
import Synchronization

/// Availability of the on-device separation model, independent of ordinary playback.
public enum KaraokeModelState: String, Sendable {
    /// No warmed model is available yet.
    case unavailable
    /// The model is loading and running its first prediction in the background.
    case loading
    /// The warmed model can separate incoming PCM.
    case ready
    /// Loading, warm-up, or separation failed; the original audio continues.
    case failed
}

#if DEBUG
/// `-SongbirdDebugKaraokeTrace`: logs seeks, holds, stem scheduling and starts, to find unsplit audio on the phone.
enum KaraokeTrace {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugKaraokeTrace")

    static func log(_ message: @autoclosure () -> String) {
        guard isOn else { return }
        print(String(format: "KARAOKETRACE t=%.3f ", ProcessInfo.processInfo.systemUptime) + message())
    }
}
#endif

/// One completed separation segment's live diagnostics.
public struct KaraokeSegmentStatus: Sendable {
    /// The model's current availability.
    public let state: KaraokeModelState
    /// Final separated audio ahead of the current song's playhead, in seconds.
    public let ahead: TimeInterval
    /// Processing time for this segment, in milliseconds.
    public let milliseconds: Double
}

@MainActor
@Observable
final class KaraokePlayback {
    private(set) var state: KaraokeModelState = .unavailable
    private(set) var ahead: TimeInterval = 0
    /// The song is waiting for its first separated stems, which the interface shows.
    private(set) var isHolding = false
    @ObservationIgnored var onReady: (() -> Void)?
    @ObservationIgnored var onSegment: ((KaraokeSegmentStatus) -> Void)?
    @ObservationIgnored private var url: URL?
    /// The vocals-only model run beside the main one, when the phone has it.
    @ObservationIgnored private var vocalsURL: URL?
    @ObservationIgnored private var computeUnits: MLComputeUnits = .cpuAndGPU
    @ObservationIgnored private(set) var modelTask: Task<Void, Never>?
    /// The main model on the CPU, splitting while the GPU compiles its shaders.
    @ObservationIgnored private(set) var standInTask: Task<Void, Never>?
    /// How long the GPU's first prediction may run before the CPU stands in. Once iOS has the shaders it takes
    /// about 0.2 s on an iPhone 17 Pro.
    @ObservationIgnored var standInDelay: Duration = .seconds(1)
    @ObservationIgnored private var modelRevision = UUID()
    @ObservationIgnored private var separator: StemSeparation?
    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var sessions: [ObjectIdentifier: KaraokeSongStream] = [:]
    @ObservationIgnored private var reservedThrough: [ObjectIdentifier: Int] = [:]
    @ObservationIgnored private var scheduledStems: [ObjectIdentifier: KaraokeScheduledStems] = [:]
    /// Each song's separated stems by track, kept across seeks and lyric taps so a jump into audio already split
    /// plays at once. Only songs in the queue window keep theirs, and nothing goes to disk, since
    /// stems can be split again for any song.
    @ObservationIgnored private var stemCache: [String: KaraokeStemCache] = [:]
    /// How often each song's recording has changed: stems of the one before, still being split then, aren't kept.
    @ObservationIgnored private var recordingChanges: [String: Int] = [:]
    @ObservationIgnored private weak var currentSong: EngineSong?
    @ObservationIgnored private weak var joiningSong: EngineSong?
    @ObservationIgnored private(set) var scheduledRanges: [Range<AVAudioFramePosition>] = []
    /// iOS refuses GPU work from an app in the background, so a split there fails though nothing is wrong. Karaoke
    /// then stopped for good and showed "!" on return. Splitting waits for the app to come back
    /// instead; the stems already split keep playing meanwhile.
    @ObservationIgnored private(set) var waitsForForeground = false
    @ObservationIgnored private var isInBackground = false
    /// In the background karaoke splits on the CPU with the main model alone (about 3 s per 8 s of song on an
    /// iPhone 17 Pro), so it keeps up.
    @ObservationIgnored private(set) var splitsOnCPU = false
    @ObservationIgnored private(set) var unitsTask: Task<Void, Never>?
    @ObservationIgnored private var unitsRevision = UUID()
    // Offline tests supply separator loads without opening a compiled model.
    @ObservationIgnored var loadSeparation: @Sendable (URL, URL?, MLComputeUnits) async throws -> StemSeparation = {
        url, vocalsURL, units in
        let model = try await StemSeparator(compiledModelURL: url, computeUnits: units)
        var vocals: StemSeparator?
        if let vocalsURL { vocals = try? await StemSeparator(compiledModelURL: vocalsURL, computeUnits: units) }
        // The first prediction is the slow one (it compiles the GPU's shaders after an install); it runs here, not
        // on the song.
        let silence = [Float](repeating: 0, count: StemSegmentPlan.segmentLength)
        _ = try await model.separateSegment(left: silence, right: silence)
        if let loaded = vocals, (try? await loaded.separateSegment(left: silence, right: silence)) == nil {
            vocals = nil
        }
        return KaraokePlayback.separation(model, vocals: vocals)
    }
    /// Loads the models and runs their first prediction, reporting when the main model's begins and ends. Offline
    /// tests supply their own.
    @ObservationIgnored var warmSeparation:
        @Sendable (URL, URL?, MLComputeUnits, @escaping @Sendable (Bool) async -> Void) async throws -> StemSeparation =
            { url, vocalsURL, units, predicting in
                let model = try await StemSeparator(compiledModelURL: url, computeUnits: units)
                let silence = [Float](repeating: 0, count: StemSegmentPlan.segmentLength)
                await predicting(true)
                _ = try await model.separateSegment(left: silence, right: silence)
                await predicting(false)
                // A vocals model that won't load leaves karaoke on the main model alone.
                var vocals: StemSeparator?
                if let vocalsURL,
                    let loaded = try? await StemSeparator(compiledModelURL: vocalsURL, computeUnits: units),
                    (try? await loaded.separateSegment(left: silence, right: silence)) != nil
                {
                    vocals = loaded
                }
                return KaraokePlayback.separation(model, vocals: vocals)
            }

    deinit {
        modelTask?.cancel()
        standInTask?.cancel()
        unitsTask?.cancel()
    }

    /// The app left or came back to the foreground. Leaving, splitting moves to the CPU; coming back, to the GPU again
    /// once its model has loaded. Until the CPU model is ready a failed split waits, and the song holds when the split
    /// stems run out.
    func setInBackground(_ inBackground: Bool) {
        guard isInBackground != inBackground else { return }
        isInBackground = inBackground
        if !inBackground {
            waitsForForeground = false
            // A failed CPU load leaves the foreground's GPU separator intact.
            if state == .failed, separator != nil, !splitsOnCPU { state = .ready }
        }
        cancelSeparatorLoad()
        loadSeparatorIfNeeded()
        if !inBackground { onReady?() }
    }

    /// Loads other compute units while the active separator's scheduled stems keep playing.
    private func loadSeparator(url: URL, vocalsURL: URL?, units: MLComputeUnits, onCPU: Bool) {
        let revision = modelRevision
        let unitsRevision = UUID()
        self.unitsRevision = unitsRevision
        let load = loadSeparation
        unitsTask = Task.detached(priority: .userInitiated) { [weak self] in
            let separate: StemSeparation?
            do {
                let loaded = try await load(url, vocalsURL, units)
                try Task.checkCancellation()
                separate = loaded
            } catch { separate = nil }
            await self?.finishedSeparatorLoad(separate, onCPU: onCPU, revision: revision, unitsRevision: unitsRevision)
        }
    }

    private func cancelSeparatorLoad() {
        unitsRevision = UUID()
        unitsTask?.cancel()
        unitsTask = nil
    }

    private func finishedSeparatorLoad(_ separate: StemSeparation?, onCPU: Bool, revision: UUID, unitsRevision: UUID) {
        // A cancelled load can finish after its replacement; it must not clear the replacement's task.
        guard unitsRevision == self.unitsRevision else { return }
        unitsTask = nil
        guard revision == modelRevision, state == .ready, separator != nil, onCPU == isInBackground else { return }
        guard let separate else {
            if onCPU {
                state = .failed
                waitsForForeground = false
                cancelStreams()
                isHolding = false
            }
            // If the GPU cannot load on return, the working CPU separator can keep splitting.
            onReady?()
            return
        }
        swapSeparator(separate, onCPU: onCPU)
    }

    func swapSeparator(_ separate: @escaping StemSeparation, onCPU: Bool) {
        separator = separate
        splitsOnCPU = onCPU
        waitsForForeground = false
        // Sessions split with the separator they started with; new ones pick up from the cache at the playhead.
        cancelStreams()
        onReady?()
    }

    /// A split that fails in the background waits for the foreground instead of turning karaoke off.
    private func splitFailed() {
        guard !isInBackground else {
            waitsForForeground = true
            cancelStreams()
            onReady?()
            return
        }
        state = .failed
        cancelStreams()
        isHolding = false
        onReady?()
    }

    /// Graphs built while a model or separator is configured include the stem players.
    var isConfigured: Bool { url != nil || separator != nil }

    func configure(url: URL?, vocalsURL: URL? = nil, computeUnits: MLComputeUnits) {
        guard self.url != url || self.vocalsURL != vocalsURL || self.computeUnits != computeUnits else { return }
        self.url = url
        self.vocalsURL = vocalsURL
        self.computeUnits = computeUnits
        modelRevision = UUID()
        modelTask?.cancel()
        modelTask = nil
        cancelStandIn()
        cancelSeparatorLoad()
        separator = nil
        splitsOnCPU = false
        waitsForForeground = false
        stemCache.removeAll()
        cancelStreams()
        state = .unavailable
        if enabled { warmUp() }
    }

    func setEnabled(_ enabled: Bool, joining song: EngineSong? = nil) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        joiningSong = enabled ? song : nil
        if enabled {
            if separator != nil { state = .ready }
            warmUp()
            loadSeparatorIfNeeded()
        } else {
            cancelSeparatorLoad()
            cancelStreams()
            isHolding = false
        }
    }

    private func loadSeparatorIfNeeded() {
        // While the first load runs, its GPU model takes over from a CPU stand-in when it is ready.
        guard enabled, state == .ready, computeUnits != .cpuOnly,
            separator != nil, unitsTask == nil, modelTask == nil, let url
        else { return }
        if isInBackground, !splitsOnCPU {
            loadSeparator(url: url, vocalsURL: nil, units: .cpuOnly, onCPU: true)
        } else if !isInBackground, splitsOnCPU {
            loadSeparator(url: url, vocalsURL: vocalsURL, units: computeUnits, onCPU: false)
        }
    }

    func warmUp() {
        guard separator == nil, modelTask == nil, let url else { return }
        state = .loading
        let revision = modelRevision
        let units = computeUnits
        let vocalsURL = vocalsURL
        let warm = warmSeparation
        let report: @Sendable (Bool) async -> Void = { [weak self] predicting in
            await self?.firstPrediction(predicting, units: units, revision: revision)
        }
        modelTask = Task.detached(priority: .utility) { [weak self] in
            do {
                let separate = try await warm(url, vocalsURL, units, report)
                try Task.checkCancellation()
                await self?.loaded(separate, revision: revision)
            } catch is CancellationError {
                return
            } catch {
                await self?.failed(revision: revision)
            }
        }
    }

    /// After each install the GPU's first prediction compiles the model's Metal shaders: about 900 of them, 46 s on
    /// an iPhone 17 Pro, against 0.2 s once iOS has them. When it runs long, the main model splits on the CPU
    /// meanwhile (faster than the song plays) and the GPU takes over when it is ready.
    private func firstPrediction(_ predicting: Bool, units: MLComputeUnits, revision: UUID) {
        guard revision == modelRevision else { return }
        guard predicting else {
            // The rest of the GPU load takes seconds; a stand-in still loading isn't worth finishing.
            if separator == nil { cancelStandIn() }
            return
        }
        guard units != .cpuOnly, standInTask == nil, let url else { return }
        let delay = standInDelay
        let load = loadSeparation
        standInTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await Task.sleep(for: delay)
                let separate = try await load(url, nil, .cpuOnly)
                try Task.checkCancellation()
                await self?.standInLoaded(separate, revision: revision)
            } catch is CancellationError {
                return
            } catch {
                await self?.standInFailed(revision: revision)
            }
        }
    }

    private func standInLoaded(_ separate: @escaping StemSeparation, revision: UUID) {
        guard revision == modelRevision else { return }
        standInTask = nil
        // Also when the GPU load has failed meanwhile (it does in the background): the CPU keeps karaoke going.
        guard separator == nil else { return }
        separator = separate
        splitsOnCPU = true
        state = .ready
        onReady?()
    }

    private func standInFailed(revision: UUID) {
        guard revision == modelRevision else { return }
        standInTask = nil
        // The GPU load may still finish; if it has already failed, nothing can split.
        if modelTask == nil, separator == nil { failed(revision: revision) }
    }

    private func cancelStandIn() {
        standInTask?.cancel()
        standInTask = nil
    }

    private func loaded(_ separate: @escaping StemSeparation, revision: UUID) {
        guard revision == modelRevision else { return }
        modelTask = nil
        cancelStandIn()
        if separator != nil, splitsOnCPU {
            // The CPU stand-in has been splitting. In the background it carries on, and the GPU loads again on
            // return; iOS refuses GPU work there anyway.
            if !isInBackground { swapSeparator(separate, onCPU: false) }
            return
        }
        separator = separate
        splitsOnCPU = computeUnits == .cpuOnly
        state = .ready
        loadSeparatorIfNeeded()
        onReady?()
    }

    private nonisolated static func separation(_ model: StemSeparator, vocals: StemSeparator?) -> StemSeparation {
        guard let vocals else { return { try await model.separateSegment(left: $0.left, right: $0.right) } }
        // Both models split the same segment at once; the vocals come from the vocals-only model.
        return { segment in
            async let full = model.separateSegment(left: segment.left, right: segment.right)
            async let voice = vocals.separateSegment(left: segment.left, right: segment.right)
            return try await full.withVocals(from: voice)
        }
    }

    private func failed(revision: UUID) {
        guard revision == modelRevision else { return }
        modelTask = nil
        // A CPU stand-in splitting, or still loading, carries on; the GPU is tried again on the next return to the
        // foreground.
        if separator != nil || standInTask != nil { return }
        state = .failed
        cancelStreams()
        isHolding = false
        onReady?()
    }

    // Offline tests supply deterministic stems without loading a model or opening audio hardware.
    func useSeparator(_ separate: @escaping StemSeparation) {
        modelTask?.cancel()
        modelTask = nil
        cancelStandIn()
        cancelSeparatorLoad()
        modelRevision = UUID()
        stemCache.removeAll()
        cancelStreams()
        separator = separate
        splitsOnCPU = false
        waitsForForeground = false
        state = .ready
        onReady?()
    }

    /// Another file stands for the song from now on. Its old stems would sing the old recording over the new one.
    func recordingChanged(ofTrackID id: String) {
        recordingChanges[id, default: 0] += 1
        stemCache[id] = nil
    }

    /// Whether songs are being split. While a model loads they play as they are, or wait.
    var isSplitting: Bool { enabled && state == .ready && !waitsForForeground && separator != nil }

    /// Whether the stems of a source that waits for its turn cover its next seconds, so that the song goes over to it
    /// without a hold.
    func hasSplit(
        _ song: EngineSong, graph: AudioGraph, at frame: AVAudioFramePosition, seconds: TimeInterval
    ) -> Bool {
        let rate = graph.format.sampleRate
        let base = Int((song.basePosition * rate).rounded())
        let played = Int(song.played(at: frame))
        guard let run = stemCache[song.stemsID]?.run(from: base + played) else { return false }
        let through = run.through - base
        return through >= played + Int(rate * seconds)
            || (song.snapshot.ended && through >= Int(song.snapshot.generated))
    }

    func isJoining(_ song: EngineSong) -> Bool { joiningSong === song }

    /// The song goes on from the source that was opening for it. The stems split from that one take the place of the old
    /// one's, which would sing the old recording over it. A song karaoke hadn't joined yet is still joined as it plays.
    func sourceChanged(to song: EngineSong, joins: Bool) {
        let stems = stemCache.removeValue(forKey: song.stemsID)
        recordingChanged(ofTrackID: song.track.id)
        song.waitingStems = nil
        stemCache[song.stemsID] = stems
        if joins { joiningSong = song }
    }

    func retainSongs(_ songs: [EngineSong]) {
        let identities = Set(songs.map(ObjectIdentifier.init))
        let kept = Set(songs.map(\.stemsID))
        stemCache = stemCache.filter { kept.contains($0.key) }
        for key in Array(sessions.keys) where !identities.contains(key) {
            sessions.removeValue(forKey: key)?.cancel()
            reservedThrough.removeValue(forKey: key)
        }
        reservedThrough = reservedThrough.filter { identities.contains($0.key) }
        scheduledStems = scheduledStems.filter { identities.contains($0.key) }
    }

    func cancelStreams(clearReservations: Bool = false) {
        for session in sessions.values { session.cancel() }
        sessions.removeAll()
        ahead = 0
        if clearReservations {
            reservedThrough.removeAll()
            scheduledStems.removeAll()
            scheduledRanges.removeAll()
            currentSong = nil
            joiningSong = nil
        } else {
            reservedThrough = scheduledStems.compactMapValues(\.through)
        }
    }

    func feed(_ song: EngineSong, graph: AudioGraph, at frame: AVAudioFramePosition) {
        guard enabled, state == .ready, !waitsForForeground, let separator else { return }
        let identity = ObjectIdentifier(song)
        let session: KaraokeSongStream
        if let existing = sessions[identity] {
            session = existing
        } else {
            let origin = Int(song.played(at: frame))
            let through = max(origin, reservedThrough[identity] ?? origin)
            let continuing = through > origin
            // Stems already split for this song play from the cache; separation picks up where they end. A seek starts
            // the song's frames at zero, so the cache keeps frames from the song's start and each timeline moves them.
            let base = Int((song.basePosition * graph.format.sampleRate).rounded())
            let cached = stemCache[song.stemsID]?.run(from: base + through).map { run in
                (segments: run.segments.map { $0.moved(by: -base) }, through: run.through - base)
            }
            let trackID = song.track.id
            let stemsID = song.stemsID
            let changes = recordingChanges[trackID]
            // Only enabling karaoke during playback joins the plain mix; seeks hold for full cancellation.
            session = KaraokeSongStream(
                origin: cached?.through ?? through, sampleRate: graph.format.sampleRate,
                fadesIn: joiningSong === song,
                continuingThrough: continuing ? reservedThrough[identity] : nil, separate: separator
            ) { [weak self, weak song, weak graph] result in
                guard let self, let song, let graph, let active = self.sessions[identity],
                    active.id == result.sessionID, !active.schedule.token.isCancelled
                else { return }
                if result.failed {
                    self.splitFailed()
                    return
                }
                if let stems = result.stems {
                    active.pending.append(stems)
                    active.separatedThrough = stems.end
                    if self.recordingChanges[trackID] == changes {
                        self.stemCache[stemsID, default: KaraokeStemCache()].add(stems.moved(by: base))
                    }
                }
                self.schedule(song, graph: graph, at: graph.frame)
                if let timing = result.timing {
                    self.updateAhead(self.currentSong, graph: graph, at: graph.frame)
                    self.onSegment?(
                        KaraokeSegmentStatus(state: self.state, ahead: self.ahead, milliseconds: timing.seconds * 1_000)
                    )
                }
            }
            if let cached {
                session.pending = cached.segments
                session.separatedThrough = cached.through
                // Cached stems schedule from the playhead, not from where separation resumes.
                reservedThrough[identity] = through
            }
            sessions[identity] = session
        }
        // A whole song decodes ahead with karaoke on; the separator's queue takes it as it has room. A full queue
        // waits for the next tick (it held 128 chunks, and treating a full one as a failure showed "!").
        submitting: for chunk in song.chunks {
            let offset = max(Int(chunk.offset), session.submittedThrough)
            guard offset < Int(chunk.end) else { continue }
            switch session.submit(chunk.buffer, offset: offset, discarding: offset - Int(chunk.offset)) {
            case .accepted: continue
            case .full: break submitting
            case .closed:
                splitFailed()
                return
            }
        }
        if song.snapshot.ended, session.submittedThrough >= Int(song.snapshot.generated), !session.finish() {
            splitFailed()
            return
        }
        schedule(song, graph: graph, at: frame)
    }

    func schedule(_ song: EngineSong, graph: AudioGraph, at frame: AVAudioFramePosition) {
        let identity = ObjectIdentifier(song)
        guard song.waitingStems == nil, let session = sessions[identity], let start = song.startFrame else { return }
        let coverage = scheduledStems[identity, default: KaraokeScheduledStems()]
        scheduledStems[identity] = coverage
        let minimum = max(Int(song.played(at: frame)), reservedThrough[identity] ?? session.origin)
        let midSong = song.played(at: frame) > 0
        // A playing graph needs 50 ms of lead; a held one starts with the stems at its first frame.
        let lead = midSong && graph.playing ? AVAudioFramePosition((graph.format.sampleRate * 0.05).rounded(.up)) : 0
        let earliest = max(start + AVAudioFramePosition(minimum), frame + lead)
        // Only the next stretch goes to the stem players; the rest waits here (and in the cache), so a whole song split
        // ahead isn't also copied into the engine's queues.
        let horizon = Int(song.played(at: frame)) + Int(graph.format.sampleRate * Self.scheduledAhead)
        let pending = session.pending.filter { $0.offset < horizon }
        session.pending.removeAll { $0.offset < horizon }
        for stems in pending {
            reservedThrough[identity] = max(reservedThrough[identity] ?? 0, stems.end)
            graph.scheduleStems(
                stems, on: song.deck, songStart: start, notBefore: earliest, schedule: session.schedule,
                coverage: coverage
            ) { [weak self, weak graph] range in
                guard let self, let graph, self.scheduledStems[identity] === coverage else { return }
                // Cancelled sessions still own any buffers that reached the players before cancellation.
                self.reservedThrough[identity] = max(self.reservedThrough[identity] ?? 0, Int(range.upperBound - start))
                #if DEBUG
                KaraokeTrace.log(
                    "scheduled \(range) stems=\(stems.offset)..<\(stems.end) earliest=\(earliest) graphFrame=\(graph.frame) playing=\(graph.playing)"
                )
                #endif
                self.scheduledRanges.append(range)
                if self.scheduledRanges.count > 16 { self.scheduledRanges.removeFirst() }
                self.onReady?()
            }
        }
    }

    /// With karaoke on, starts and seeks wait (as loading or buffering) until stems on the players cover the playhead
    /// and its lead (holding is better than playing audio that isn't split). Enabling during playback
    /// joins ahead with a fade; a failed separation turns karaoke off. The next song's stems are prepared before it
    /// starts, so ordinary song changes don't wait.
    func holdsStart(_ song: EngineSong, graph: AudioGraph, at frame: AVAudioFramePosition) -> Bool {
        let holds: Bool
        if !enabled || state == .failed {
            holds = false
        } else if state != .ready || separator == nil {
            holds = joiningSong !== song
        } else {
            let margin = Int(graph.format.sampleRate * 0.5)
            let identity = ObjectIdentifier(song)
            let played = Int(song.played(at: frame))
            let confirmedThrough = scheduledStems[identity]?.through(from: played)
            // At EOF no further stems can supply the usual lead, even for a song shorter than the margin.
            let complete = song.snapshot.ended && (confirmedThrough ?? 0) >= Int(song.snapshot.generated)
            // A seek can land just before the end of a cached segment. Its short tail cannot release the hold while
            // the following stems are still queued, cancelled or separated but not yet on the players.
            let covered = confirmedThrough != nil && (complete || (confirmedThrough ?? played) > played + margin)
            // Enabling during playback keeps the song moving until cancellation joins ahead with a fade.
            holds = joiningSong === song ? false : !covered
            if covered, joiningSong === song { joiningSong = nil }
            #if DEBUG
            if holds != isHolding || !holds {
                KaraokeTrace.log(
                    "hold=\(holds) frame=\(frame) played=\(played) confirmed=\(confirmedThrough ?? played) playing=\(graph.playing) ranges=\(scheduledRanges.suffix(3))"
                )
            }
            #endif
        }
        if isHolding != holds { isHolding = holds }
        return holds
    }

    /// Seconds of separated stems handed to the stem players ahead of the playhead.
    static let scheduledAhead: TimeInterval = 20

    func updateAhead(_ song: EngineSong?, graph: AudioGraph, at frame: AVAudioFramePosition) {
        currentSong = song
        let value =
            song.flatMap { song in
                sessions[ObjectIdentifier(song)].map {
                    max(0, Double($0.separatedThrough - Int(song.played(at: frame))) / graph.format.sampleRate)
                }
            } ?? 0
        if abs(ahead - value) >= 0.05 || value == 0 { ahead = value }
    }

    func settle() async {
        for session in sessions.values { await session.settle() }
    }
}

// `ranges` guards confirmed player coverage, shared by the node operations queue and the main actor.
final class KaraokeScheduledStems: Sendable {
    private let ranges = Mutex<[Range<Int>]>([])

    var through: Int? { ranges.withLock { $0.last?.upperBound } }

    func through(from frame: Int) -> Int? { ranges.withLock { $0.first { $0.contains(frame) }?.upperBound } }

    func record(_ range: Range<Int>) {
        ranges.withLock {
            if let last = $0.last, range.lowerBound <= last.upperBound {
                $0[$0.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                $0.append(range)
            }
        }
    }
}

private struct KaraokeWorkerResult: Sendable {
    let sessionID: UUID
    var stems: KaraokeStemBuffers?
    var timing: StemSegmentTiming?
    var failed = false
}

// The decoding thread finishes writing before publishing PCM; the utility worker only reads it.
private struct KaraokePCMInput: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer?
    let offset: Int
    let discard: Int
    var barrier: KaraokePCMBarrier?
}

private final class KaraokePCMBarrier: Sendable {
    private let finish: Mutex<(@Sendable (Bool) -> Void)?>

    init(_ finish: @escaping @Sendable (Bool) -> Void) { self.finish = Mutex(finish) }

    /// `reached` is false when the marker never entered the queue.
    func resume(_ reached: Bool = true) {
        let pending = finish.withLock { value in
            let result = value
            value = nil
            return result
        }
        pending?(reached)
    }
}

@MainActor
private final class KaraokeSongStream {
    let id = UUID()
    let origin: Int
    let schedule: KaraokeStemSchedule
    var submittedThrough: Int
    var separatedThrough: Int
    var pending: [KaraokeStemBuffers] = []
    private let input: AsyncStream<KaraokePCMInput>.Continuation
    private var worker: Task<Void, Never>?
    private var ended = false
    private var barriers: [UUID: KaraokePCMBarrier] = [:]

    init(
        origin: Int, sampleRate: Double, fadesIn: Bool, continuingThrough: Int?,
        separate: @escaping StemSeparation, receive: @escaping @MainActor @Sendable (KaraokeWorkerResult) -> Void
    ) {
        self.origin = origin
        submittedThrough = origin
        separatedThrough = origin
        schedule = KaraokeStemSchedule(fadesIn: fadesIn, continuingThrough: continuingThrough)
        let channel = AsyncStream<KaraokePCMInput>.makeStream(bufferingPolicy: .bufferingOldest(128))
        input = channel.continuation
        let id = id
        let token = schedule.token
        worker = Task.detached(priority: .utility) {
            guard
                let format = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)
            else {
                await receive(KaraokeWorkerResult(sessionID: id, failed: true))
                return
            }
            let stream = StemStream(sampleRate: sampleRate, origin: origin, separate: separate)
            for await request in channel.stream {
                if let barrier = request.barrier {
                    barrier.resume()
                    continue
                }
                guard !Task.isCancelled, !token.isCancelled else { continue }
                do {
                    let samples: StereoStem
                    if let buffer = request.buffer, let channels = buffer.floatChannelData {
                        let length = Int(buffer.frameLength) - request.discard
                        samples = StereoStem(
                            left: Array(
                                UnsafeBufferPointer(start: channels[0].advanced(by: request.discard), count: length)),
                            right: Array(
                                UnsafeBufferPointer(start: channels[1].advanced(by: request.discard), count: length))
                        )
                    } else {
                        samples = StereoStem(left: [], right: [])
                    }
                    let outputs = try await stream.append(
                        samples, at: request.offset, endOfInput: request.buffer == nil)
                    for output in outputs {
                        try Task.checkCancellation()
                        let buffers =
                            output.mix.vocals.left.isEmpty
                            ? nil : try KaraokeStemBuffers(output: output, format: format)
                        await receive(KaraokeWorkerResult(sessionID: id, stems: buffers, timing: output.timing))
                    }
                } catch is CancellationError {
                    continue
                } catch {
                    await receive(KaraokeWorkerResult(sessionID: id, failed: true))
                }
            }
        }
    }

    deinit {
        schedule.token.cancel()
        input.finish()
        worker?.cancel()
        for barrier in barriers.values { barrier.resume() }
    }

    enum Submission { case accepted, full, closed }

    func submit(_ buffer: AVAudioPCMBuffer, offset: Int, discarding: Int) -> Submission {
        guard !ended else { return .accepted }
        switch input.yield(KaraokePCMInput(buffer: buffer, offset: offset, discard: discarding)) {
        case .enqueued:
            submittedThrough = offset + Int(buffer.frameLength) - discarding
            return .accepted
        case .dropped: return .full
        case .terminated: return .closed
        @unknown default: return .closed
        }
    }

    /// False only when the queue is closed; a full one tries again on the next feed.
    func finish() -> Bool {
        guard !ended else { return true }
        switch input.yield(KaraokePCMInput(buffer: nil, offset: submittedThrough, discard: 0)) {
        case .enqueued:
            ended = true
            return true
        case .dropped: return true
        case .terminated: return false
        @unknown default: return false
        }
    }

    /// Waits until the separator has worked through everything submitted so far. A full queue (a whole song decoded
    /// ahead) takes the marker once it has room.
    func settle() async {
        while !schedule.token.isCancelled {
            let identity = UUID()
            let reached = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let barrier = KaraokePCMBarrier { continuation.resume(returning: $0) }
                barriers[identity] = barrier
                let result = input.yield(
                    KaraokePCMInput(buffer: nil, offset: submittedThrough, discard: 0, barrier: barrier))
                switch result {
                case .enqueued: return
                case .dropped: barrier.resume(false)
                default: barrier.resume(true)
                }
            }
            barriers.removeValue(forKey: identity)
            if reached { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func cancel() {
        schedule.token.cancel()
        input.finish()
        worker?.cancel()
        worker = nil
        for barrier in barriers.values { barrier.resume() }
        barriers.removeAll()
    }
}

/// One song's separated stems, in order. A run from a position chains segments that meet end to start; segments that
/// overlap the run (separated again from another seek) are skipped so nothing is cancelled twice.
struct KaraokeStemCache {
    private(set) var segments: [KaraokeStemBuffers] = []

    mutating func add(_ stems: KaraokeStemBuffers) {
        guard !segments.contains(where: { $0.offset == stems.offset && $0.end == stems.end }) else { return }
        let index = segments.firstIndex { $0.offset > stems.offset } ?? segments.endIndex
        segments.insert(stems, at: index)
    }

    func run(from position: Int) -> (segments: [KaraokeStemBuffers], through: Int)? {
        guard let first = segments.last(where: { $0.offset <= position && $0.end > position }) else { return nil }
        var run = [first]
        var through = first.end
        for segment in segments where segment.offset == through {
            run.append(segment)
            through = segment.end
        }
        return (run, through)
    }
}
