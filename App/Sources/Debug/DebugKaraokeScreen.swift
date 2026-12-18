#if DEBUG
import SongbirdModels
import AVFAudio
import CoreML
import Darwin
import Foundation
import Observation
import PlaybackEngine
import SwiftUI

@MainActor
struct DebugKaraokeScreen: View {
    @State private var model = DebugKaraokeModel()
    @State private var showsStems = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(model.title)
                    LabeledContent("Model", value: model.modelState.rawValue)
                    LabeledContent(
                        "Separation ahead", value: model.ahead.formatted(.number.precision(.fractionLength(2))) + " s")
                    LabeledContent(
                        "Position",
                        value: (model.player?.position ?? 0).formatted(.number.precision(.fractionLength(1))) + " s")
                    if let error = model.error { Text(error).foregroundStyle(.secondary) }
                }
                Section {
                    level("Vocals", stem: .vocals)
                    Button("Stems", systemImage: "slider.horizontal.3") { showsStems.toggle() }
                    if showsStems {
                        level("Drums", stem: .drums)
                        level("Bass", stem: .bass)
                        level("Other", stem: .other)
                    }
                }
                Section {
                    Button(model.player?.status == .playing ? "Pause" : "Play") { model.player?.togglePlayPause() }
                    Button("Restart") { model.player?.seek(to: 0) }
                }
            }
            .monospacedDigit()
            .navigationTitle("Karaoke")
        }
        .task { await model.start() }
        .task { await model.sweepIfRequested() }
        .onDisappear { model.stop() }
    }

    private func level(_ title: String, stem: DebugKaraokeStem) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: model.level(stem).formatted(.percent.precision(.fractionLength(0))))
            Slider(value: Binding(get: { model.level(stem) }, set: { model.setLevel($0, stem: stem) }), in: 0...1)
                .accessibilityLabel(title)
        }
    }
}

private enum DebugKaraokeStem: String {
    case vocals, drums, bass, other
}

@MainActor
@Observable
private final class DebugKaraokeModel {
    var player: AudioPlayer?
    var title = "Preparing local audio…"
    var error: String?
    private var levels = KaraokeSettings()
    private var compiling = false
    #if os(iOS)
    @ObservationIgnored private let audioSession = AudioSessionController()
    #endif

    var modelState: KaraokeModelState {
        if compiling { return .loading }
        if error != nil, player?.karaokeModelState == .unavailable { return .failed }
        return player?.karaokeModelState ?? .unavailable
    }
    var ahead: TimeInterval { player?.karaokeAhead ?? 0 }

    func start() async {
        guard player == nil else { return }
        do {
            let fixture = try await Task.detached(priority: .utility) { try DebugKaraokeFixture.locate() }.value
            try Task.checkCancellation()
            #if os(iOS)
            try await audioSession.activate()
            try Task.checkCancellation()
            #endif
            let audio = AudioPlayer(resolver: fixture, sources: fixture.sources)
            audio.onKaraokeSegment = { segment in
                print(
                    String(
                        format: "KARAOKE state=%@ ahead=%.3f segment=%.1f", locale: Locale(identifier: "en_US_POSIX"),
                        segment.state.rawValue, segment.ahead, segment.milliseconds
                    ))
            }
            player = audio
            title = fixture.url?.lastPathComponent ?? "60 s synthetic stereo"
            // The model is configured before the first load, so the player's graph includes the stem players.
            compiling = true
            defer { compiling = false }
            let compiled = try await Task.detached(priority: .utility) {
                let documents = try FileManager.default.url(
                    for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                return try DebugStemsModel.compiledURL(from: DebugStemsModel.sourceURL(in: documents)).url
            }.value
            try Task.checkCancellation()
            audio.setKaraokeModel(at: compiled, computeUnits: .cpuAndGPU)
            audio.warmUpKaraokeModel()
            audio.karaoke = levels
            audio.load(
                PlayableTrack(id: "karaoke-fixture", title: title, artist: "Local fixture", duration: fixture.duration),
                next: nil)
        } catch is CancellationError {
            stop()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func level(_ stem: DebugKaraokeStem) -> Float {
        switch stem {
        case .vocals: levels.vocals
        case .drums: levels.drums
        case .bass: levels.bass
        case .other: levels.other
        }
    }

    func setLevel(_ level: Float, stem: DebugKaraokeStem) {
        guard self.level(stem) != level else { return }
        switch stem {
        case .vocals: levels.vocals = level
        case .drums: levels.drums = level
        case .bass: levels.bass = level
        case .other: levels.other = level
        }
        player?.karaoke = levels
        print(String(format: "KARAOKE level %@=%.3f", locale: Locale(identifier: "en_US_POSIX"), stem.rawValue, level))
    }

    func sweepIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugKaraokeSweep") else { return }
        let start = ContinuousClock.now
        while !Task.isCancelled {
            let elapsed = start.duration(to: .now).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            let phase = seconds.truncatingRemainder(dividingBy: 4) / 4
            setLevel(Float(abs(2 * phase - 1)), stem: .vocals)
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
    }

    func stop() {
        player?.stop()
        #if os(iOS)
        Task { [audioSession] in await audioSession.deactivate() }
        #endif
    }
}

private struct DebugKaraokeFixture: StreamResolving {
    let url: URL?
    let duration: TimeInterval

    static func locate() throws -> Self {
        let documents = try FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let directory = documents.appending(path: "Stems", directoryHint: .isDirectory)
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        let url = files.sorted { $0.lastPathComponent < $1.lastPathComponent }.first {
            $0.deletingPathExtension().lastPathComponent == "karaoke-test"
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        guard let url else { return Self(url: nil, duration: 60) }
        let decoder = try StreamDecoder(source: DebugKaraokeBytes(url: url))
        return Self(url: url, duration: Double(decoder.lengthInFrames) / decoder.processingFormat.sampleRate)
    }

    func source(for track: PlayableTrack) async throws -> StreamSource {
        .file(url: url ?? URL(filePath: "/Karaoke fixture/synthetic.pcm"), headers: [:], container: url?.pathExtension)
    }

    var sources: PCMSourceFactory {
        let url = url
        return PCMSourceFactory { _, start in
            if let url {
                let source = try StreamDecoder(source: DebugKaraokeBytes(url: url))
                try source.seek(to: AVAudioFramePosition((start * source.processingFormat.sampleRate).rounded()))
                return source
            }
            return DebugKaraokeSignal(start: start)
        }
    }
}

private final class DebugKaraokeBytes: ByteSource {
    private let descriptor: Int32
    private let byteCount: Int64

    init(url: URL) throws {
        let descriptor = open(url.path(percentEncoded: false), O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0 else {
            close(descriptor)
            throw POSIXError(.EIO)
        }
        self.descriptor = descriptor
        byteCount = metadata.st_size
    }

    deinit { close(descriptor) }

    func length() throws -> Int64 { byteCount }

    func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int {
        let result = pread(descriptor, buffer, count, offset)
        guard result >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return result
    }
}

// The decoding thread uses this source; `lock` guards its cursor for PCMSource's cross-thread observations.
private final class DebugKaraokeSignal: PCMSource, @unchecked Sendable {
    let processingFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
    let knownLengthInFrames: AVAudioFramePosition? = 60 * 44_100
    private let lock = NSLock()
    private var frame: AVAudioFramePosition

    init(start: TimeInterval) { frame = AVAudioFramePosition((start * 44_100).rounded()) }

    var position: AVAudioFramePosition {
        lock.lock()
        defer { lock.unlock() }
        return frame
    }

    func seek(to frame: AVAudioFramePosition) throws {
        lock.lock()
        defer { lock.unlock() }
        self.frame = max(0, min(60 * 44_100, frame))
    }

    func read(maxFrames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        lock.lock()
        defer { lock.unlock() }
        let count = Int(min(Int64(maxFrames), 60 * 44_100 - frame))
        guard count > 0 else { return nil }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: AVAudioFrameCount(count)),
            let channels = buffer.floatChannelData
        else { throw POSIXError(.ENOMEM) }
        buffer.frameLength = AVAudioFrameCount(count)
        for index in 0..<count {
            let phase = 2 * Double.pi * Double(frame + Int64(index)) / 44_100
            channels[0][index] = Float(0.12 * sin(220 * phase) + 0.08 * sin(880 * phase))
            channels[1][index] = Float(0.12 * sin(330 * phase + 0.3) + 0.08 * sin(880 * phase))
        }
        frame += Int64(count)
        return buffer
    }
}
#endif
