import CoreML
import Foundation
import Synchronization
import Testing

@testable import PlaybackEngine

struct StemSeparatorTests {
    @Test(
        .enabled(
            if: StemSeparatorTests.modelURL != nil,
            "Set STEMS_MODEL_PATH to an existing HTDemucsCore.mlpackage to run the separation test."
        ))
    func summedStemsReconstructTenSecondsOfStereo() async throws {
        let source = try #require(Self.modelURL)
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "Stem model \(UUID().uuidString)")
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let compiled = try await MLModel.compileModel(at: source)
        defer { try? files.removeItem(at: compiled) }
        let model = directory.appending(path: "HTDemucsCore.mlmodelc")
        try files.copyItem(at: compiled, to: model)
        let separator = try await StemSeparator(compiledModelURL: model)
        let length = 10 * StemSegmentPlan.sampleRate
        let left = signal(count: length, channel: 0)
        let right = signal(count: length, channel: 1)
        let progress = Mutex<[(Int, Int)]>([])
        let timings = Mutex<[StemSegmentTiming]>([])
        let separated = try await separator.separate(
            left: left, right: right,
            progress: { completed, total in progress.withLock { $0.append((completed, total)) } },
            timing: { value in timings.withLock { $0.append(value) } }
        )
        let stems = [separated.drums, separated.bass, separated.other, separated.vocals]
        for stem in stems {
            #expect(stem.left.count == length)
            #expect(stem.right.count == length)
            #expect(stem.left.allSatisfy { $0.isFinite })
            #expect(stem.right.allSatisfy { $0.isFinite })
        }
        var signalEnergy: Double = 0
        var errorEnergy: Double = 0
        for index in 0..<length {
            let sumLeft = stems.reduce(Float.zero) { $0 + $1.left[index] }
            let sumRight = stems.reduce(Float.zero) { $0 + $1.right[index] }
            signalEnergy += Double(left[index]) * Double(left[index]) + Double(right[index]) * Double(right[index])
            let errorLeft = Double(sumLeft) - Double(left[index])
            let errorRight = Double(sumRight) - Double(right[index])
            errorEnergy += errorLeft * errorLeft + errorRight * errorRight
        }
        let snr = 10 * log10(signalEnergy / max(errorEnergy, Double.leastNonzeroMagnitude))
        #expect(snr > 10)
        let total = StemSegmentPlan(length: length).chunks.count
        let recordedProgress = progress.withLock { $0 }
        #expect(recordedProgress.map { $0.0 } == Array(1...total))
        #expect(recordedProgress.allSatisfy { $0.1 == total })
        let recordedTimings = timings.withLock { $0 }
        #expect(recordedTimings.map(\.segmentIndex) == Array(0..<total))
        #expect(recordedTimings.allSatisfy { $0.seconds > 0 })

        let completedBeforeCancellation = Mutex<Int>(0)
        let cancelled = Task {
            try await separator.separate(
                left: left, right: right,
                progress: { _, _ in
                    completedBeforeCancellation.withLock { $0 += 1 }
                    withUnsafeCurrentTask { $0?.cancel() }
                })
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let completed = completedBeforeCancellation.withLock { $0 }
        #expect(completed == 1)
        let empty = try await separator.separate(left: [], right: [])
        #expect(empty.vocals.left.isEmpty)
    }

    private static var modelURL: URL? {
        guard let path = ProcessInfo.processInfo.environment["STEMS_MODEL_PATH"], !path.isEmpty else { return nil }
        let url = URL(filePath: path)
        guard url.pathExtension == "mlpackage", FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        else {
            return nil
        }
        return url
    }

    private func signal(count: Int, channel: Int) -> [Float] {
        (0..<count).map { index in
            let phase = 2 * Double.pi * Double(index) / 44_100
            return Float(0.15 * sin(220 * phase + Double(channel)) + 0.05 * sin(880 * phase + Double(channel)))
        }
    }
}
