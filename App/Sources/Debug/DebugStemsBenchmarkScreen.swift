#if DEBUG
import CoreML
import Foundation
import PlaybackEngine
import SwiftUI

@MainActor
struct DebugStemsBenchmarkScreen: View {
    @State private var output = DebugStemsBenchmarkOutput()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Synthetic stereo · 44.1 kHz")
                        .foregroundStyle(.secondary)
                    ForEach(Array(output.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if output.isRunning {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Benchmark running…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Stem Benchmark")
        }
        .task { [output] in
            guard output.isRunning else { return }
            let worker = DebugStemsBenchmarkWorker()
            await worker.run { line in output.lines.append(line) }
            output.isRunning = false
        }
    }
}

@MainActor
@Observable
private final class DebugStemsBenchmarkOutput {
    var lines: [String] = []
    var isRunning = true
}

private actor DebugStemsBenchmarkWorker {
    typealias Report = @MainActor @Sendable (String) -> Void

    func run(report: @escaping Report) async {
        do {
            try Task.checkCancellation()
            let files = FileManager.default
            let documents = try files.url(
                for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false
            )
            let modelURL = DebugStemsModel.sourceURL(in: documents)
            guard files.fileExists(atPath: modelURL.path(percentEncoded: false)) else {
                await emit("STEMS model missing at \(modelURL.path(percentEncoded: false))", report: report)
                return
            }

            let compiledURL = try await compiledModel(at: modelURL, report: report)
            if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStemsPlan") {
                await reportPlan(compiledURL: compiledURL, report: report)
                return
            }
            let segment = try signal(count: StemSegmentPlan.segmentLength)
            // The Neural Engine goes first: loading it right after the GPU model, while that one's memory was still
            // held, crossed iOS's per-app limit on an iPhone 17 Pro (jetsam).
            let units: [(name: String, value: MLComputeUnits)] = [
                ("neuralEngine", .cpuAndNeuralEngine), ("cpuAndGPU", .cpuAndGPU), ("all", .all), ("cpuOnly", .cpuOnly),
            ]
            // The first unit's stems are the reference: the other units report how closely they match it.
            var reference: (name: String, stems: StemMix)?
            for unit in units {
                try Task.checkCancellation()
                do {
                    let stems = try await measureUnit(
                        name: unit.name, units: unit.value, compiledURL: compiledURL,
                        left: segment.left, right: segment.right, report: report
                    )
                    if let reference {
                        await emit(
                            "STEMS \(unit.name) matches \(reference.name) at \(formatted(Self.snr(reference.stems, stems))) dB",
                            report: report
                        )
                    } else {
                        reference = (unit.name, stems)
                    }
                } catch {
                    try Task.checkCancellation()
                    await emit("STEMS \(unit.name) error \(errorText(error))", report: report)
                }
            }

            try Task.checkCancellation()
            do {
                try await measureMinute(compiledURL: compiledURL, report: report)
            } catch {
                try Task.checkCancellation()
                await emit("STEMS separate 60 s error \(errorText(error))", report: report)
            }
        } catch is CancellationError {
            return
        } catch {
            await emit("STEMS error \(errorText(error))", report: report)
        }
    }

    private func compiledModel(at sourceURL: URL, report: Report) async throws -> URL {
        let compiled = try DebugStemsModel.compiledURL(from: sourceURL)
        await emit("STEMS compile \(compiled.compileSeconds.map(formatted) ?? "0")", report: report)
        return compiled.url
    }

    private func measureUnit(
        name: String, units: MLComputeUnits, compiledURL: URL,
        left: [Float], right: [Float], report: Report
    ) async throws -> StemMix {
        let loadStart = ContinuousClock.now
        let separator = try await StemSeparator(compiledModelURL: compiledURL, computeUnits: units)
        let load = elapsed(since: loadStart)
        try Task.checkCancellation()

        let firstStart = ContinuousClock.now
        _ = try await separator.separateSegment(left: left, right: right)
        let first = elapsed(since: firstStart)
        var warmed: [Double] = []
        var stems: StemMix?
        for _ in 0..<3 {
            try Task.checkCancellation()
            let start = ContinuousClock.now
            stems = try await separator.separateSegment(left: left, right: right)
            warmed.append(elapsed(since: start))
        }
        try Task.checkCancellation()
        let median = warmed.sorted()[1]
        await emit(
            "STEMS \(name) load \(formatted(load)) first \(formatted(first)) segment \(formatted(median))",
            report: report
        )
        guard let stems else { throw CancellationError() }
        return stems
    }

    /// `-SongbirdDebugStemsPlan`: where Core ML places each operation when the Neural Engine is allowed, and which
    /// operations it keeps off it (on the iPhone the "Neural Engine" model ran entirely on the CPU).
    private func reportPlan(compiledURL: URL, report: Report) async {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        do {
            let plan = try await MLComputePlan.load(contentsOf: compiledURL, configuration: configuration)
            guard case .program(let program) = plan.modelStructure else {
                await emit("STEMS plan: not an ML program", report: report)
                return
            }
            var preferred: [String: Int] = [:]
            var offNeuralEngine: [String: Int] = [:]
            var unsupportedOnNeuralEngine: [String: Int] = [:]
            func visit(_ block: MLModelStructure.Program.Block) {
                for operation in block.operations {
                    if let usage = plan.deviceUsage(for: operation) {
                        let device = Self.name(usage.preferred)
                        preferred[device, default: 0] += 1
                        if device != "neuralEngine" { offNeuralEngine[operation.operatorName, default: 0] += 1 }
                        if !usage.supported.contains(where: { Self.name($0) == "neuralEngine" }) {
                            unsupportedOnNeuralEngine[operation.operatorName, default: 0] += 1
                        }
                    } else {
                        preferred["none", default: 0] += 1
                    }
                    operation.blocks.forEach(visit)
                }
            }
            for function in program.functions.values { visit(function.block) }
            func listed(_ counts: [String: Int]) -> String {
                counts.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            }
            await emit("STEMS plan preferred: \(listed(preferred))", report: report)
            await emit("STEMS plan off the Neural Engine: \(listed(offNeuralEngine))", report: report)
            await emit(
                "STEMS plan unsupported on the Neural Engine: \(listed(unsupportedOnNeuralEngine))", report: report)
        } catch {
            await emit("STEMS plan error \(errorText(error))", report: report)
        }
    }

    private static func name(_ device: MLComputeDevice) -> String {
        switch device {
        case .cpu: "cpu"
        case .gpu: "gpu"
        case .neuralEngine: "neuralEngine"
        @unknown default: "other"
        }
    }

    /// Signal-to-difference ratio of all four stems, in dB.
    private static func snr(_ reference: StemMix, _ test: StemMix) -> Double {
        var signal = 0.0
        var noise = 0.0
        for (a, b) in [
            (reference.drums, test.drums), (reference.bass, test.bass),
            (reference.other, test.other), (reference.vocals, test.vocals),
        ] {
            for (x, y) in zip(a.left + a.right, b.left + b.right) {
                signal += Double(x) * Double(x)
                noise += Double(x - y) * Double(x - y)
            }
        }
        return 10 * log10(signal / max(noise, 1e-20))
    }

    private func measureMinute(compiledURL: URL, report: Report) async throws {
        let audio = try signal(count: 60 * 44_100)
        let separator = try await StemSeparator(compiledModelURL: compiledURL, computeUnits: .cpuAndGPU)
        try Task.checkCancellation()
        let start = ContinuousClock.now
        _ = try await separator.separate(left: audio.left, right: audio.right)
        let total = elapsed(since: start)
        try Task.checkCancellation()
        await emit(
            "STEMS separate 60 s: \(formatted(total)) total, \(formatted(60 / max(total, 0.000_001)))x realtime",
            report: report
        )
    }

    private func signal(count: Int) throws -> (left: [Float], right: [Float]) {
        try Task.checkCancellation()
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        for index in 0..<count {
            if index.isMultiple(of: 4_096) { try Task.checkCancellation() }
            let phase = 2 * Double.pi * Double(index) / 44_100
            left[index] = Float(0.15 * sin(220 * phase) + 0.05 * sin(880 * phase))
            right[index] = Float(0.15 * sin(330 * phase + 0.3) + 0.05 * sin(1_320 * phase))
        }
        return (left, right)
    }

    private func elapsed(since start: ContinuousClock.Instant) -> Double {
        let components = start.duration(to: .now).components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private func formatted(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private func errorText(_ error: any Error) -> String {
        error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
    }

    private func emit(_ line: String, report: Report) async {
        guard !Task.isCancelled else { return }
        print(line)
        await report(line)
    }
}
/// The model copied into Documents/Stems for debugging, compiled once per copy.
enum DebugStemsModel {
    /// `-SongbirdDebugStemsFolder <name>` reads another Documents folder, so a second model can sit beside the first.
    static func sourceURL(in documents: URL) -> URL {
        let arguments = ProcessInfo.processInfo.arguments
        let folder =
            arguments.firstIndex(of: "-SongbirdDebugStemsFolder")
            .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } ?? "Stems"
        return documents.appending(path: "\(folder)/HTDemucsCore.mlpackage", directoryHint: .isDirectory)
    }

    /// Reuses the compiled copy made from the same source package; a newly copied package compiles again.
    static func compiledURL(from sourceURL: URL) throws -> (url: URL, compileSeconds: Double?) {
        let files = FileManager.default
        let support = try files.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let directory = support.appending(path: "Stems", directoryHint: .isDirectory)
        let specification = sourceURL.appending(path: "Data/com.apple.CoreML/model.mlmodel")
        let modified =
            try files.attributesOfItem(atPath: specification.path(percentEncoded: false))[.modificationDate]
            as? Date ?? .distantPast
        let name = "HTDemucsCore-\(Int(modified.timeIntervalSince1970)).mlmodelc"
        let destination = directory.appending(path: name, directoryHint: .isDirectory)
        if files.fileExists(atPath: destination.path(percentEncoded: false)) { return (destination, nil) }

        try? files.removeItem(at: directory)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try Task.checkCancellation()
        let start = ContinuousClock.now
        let compiled = try MLModel.compileModel(at: sourceURL)
        defer { try? files.removeItem(at: compiled) }
        try files.moveItem(at: compiled, to: destination)
        let components = start.duration(to: .now).components
        return (destination, Double(components.seconds) + Double(components.attoseconds) / 1e18)
    }
}

/// `-SongbirdDebugStemsLoad`: separates one synthetic segment per Demucs stride (5.85 s) on the GPU while any
/// route runs, the load karaoke adds during playback, so the hitch probe can show what it costs the interface.
/// `-SongbirdDebugStemsLoadNeuralEngine` asks for the Neural Engine instead, which the iPhone runs on the CPU.
@MainActor
enum DebugStemsLoad {
    private static var task: Task<Void, Never>?

    static func startIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStemsLoad"), task == nil else { return }
        task = Task.detached(priority: .userInitiated) { await DebugStemsLoadWorker().run() }
    }
}

private actor DebugStemsLoadWorker {
    func run() async {
        do {
            let documents = try FileManager.default.url(
                for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false
            )
            let compiled = try DebugStemsModel.compiledURL(from: DebugStemsModel.sourceURL(in: documents))
            let units: MLComputeUnits =
                ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStemsLoadNeuralEngine")
                ? .cpuAndNeuralEngine : .cpuAndGPU
            let separator = try await StemSeparator(compiledModelURL: compiled.url, computeUnits: units)
            let count = StemSegmentPlan.segmentLength
            let left = (0..<count).map { Float(0.15 * sin(2 * Double.pi * 220 * Double($0) / 44_100)) }
            let right = (0..<count).map { Float(0.15 * sin(2 * Double.pi * 330 * Double($0) / 44_100)) }
            let stride = Duration.seconds(Double(StemSegmentPlan.stride) / Double(StemSegmentPlan.sampleRate))
            print("STEMS load ready")
            var index = 0
            while !Task.isCancelled {
                let next = ContinuousClock.now.advanced(by: stride)
                let start = ContinuousClock.now
                _ = try await separator.separateSegment(left: left, right: right)
                let components = start.duration(to: .now).components
                let milliseconds = Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
                print("STEMS load segment \(index) \(Int(milliseconds.rounded())) ms")
                index += 1
                try await Task.sleep(until: next)
            }
        } catch is CancellationError {
            return
        } catch {
            print("STEMS load error \(error.localizedDescription)")
        }
    }
}
#endif
