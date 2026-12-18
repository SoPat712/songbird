import CoreML
import Foundation
import Testing

@testable import PlaybackEngine

struct StemStreamTests {
    @Test func onlyThePrefixBeforeTheNextStrideIsFinal() async throws {
        let counter = StemStreamCounter()
        let stream = StemStream(sampleRate: 44_100) { _ in await counter.separate() }
        let length = StemSegmentPlan.segmentLength
        let stride = StemSegmentPlan.stride
        let almost = try await stream.append(silence(length - 1), at: 0)
        #expect(almost.isEmpty)
        let first = try await stream.append(silence(1), at: length - 1)
        let firstOutput = try #require(first.first)
        #expect(first.count == 1)
        #expect(firstOutput.offset == 0)
        #expect(firstOutput.end == stride)
        #expect(firstOutput.mix.vocals.left.allSatisfy { abs($0 - 1) < 1e-6 })

        let second = try await stream.append(silence(stride), at: length)
        let secondOutput = try #require(second.first)
        #expect(secondOutput.offset == stride)
        #expect(secondOutput.end == 2 * stride)
        let weights = StemSegmentPlan.triangleWeights()
        let overlap = length - stride
        for index in [0, overlap / 2, overlap - 1] {
            let expected = (weights[stride + index] + 2 * weights[index]) / (weights[stride + index] + weights[index])
            #expect(abs(secondOutput.mix.vocals.left[index] - expected) < 1e-6)
        }
        #expect(secondOutput.mix.vocals.left[overlap] == 2)

        let tail = try await stream.append(silence(0), at: length + stride, endOfInput: true)
        #expect(tail.count == 1)
        #expect(tail.first?.offset == 2 * stride)
        #expect(tail.last?.end == length + stride)
        let count = await counter.count
        #expect(count == 3)
    }

    @Test func resamplingKeepsOutputContiguousAcrossTheSegmentGrid() async throws {
        let rate = 48_000.0
        let count = 15 * 48_000
        let left = (0..<count).map { Float(0.2 * sin(2 * Double.pi * 997 * Double($0) / rate)) }
        let audio = StereoStem(left: left, right: left)
        let stream = StemStream(sampleRate: rate, origin: 12_345, separate: stemStreamIdentity)
        var outputs: [StemStreamOutput] = []
        for offset in Swift.stride(from: 0, to: count, by: 8_191) {
            let end = min(count, offset + 8_191)
            outputs += try await stream.append(
                StereoStem(left: Array(audio.left[offset..<end]), right: Array(audio.right[offset..<end])),
                at: 12_345 + offset, endOfInput: end == count
            )
        }
        #expect(outputs.first?.offset == 12_345)
        #expect(outputs.last?.end == 12_345 + count)
        for pair in zip(outputs, outputs.dropFirst()) { #expect(pair.0.end == pair.1.offset) }
        let reconstructed = outputs.flatMap { $0.mix.vocals.left }
        let range = 256..<(count - 256)
        var signal = 0.0
        var residual = 0.0
        for index in range {
            signal += Double(left[index]) * Double(left[index])
            let error = Double(reconstructed[index] - left[index])
            residual += error * error
        }
        #expect(10 * log10(residual / signal) < -50)
    }

    @Test(
        .enabled(
            if: StemStreamTests.modelURL != nil, "Set STEMS_MODEL_PATH to compare the streaming and whole-input grids.")
    )
    func streamingMatchesWholeInputSeparation() async throws {
        let source = try #require(Self.modelURL)
        let directory = FileManager.default.temporaryDirectory.appending(path: "Streaming stems \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let compiled: URL
        if source.pathExtension == "mlmodelc" {
            compiled = source
        } else {
            compiled = try await MLModel.compileModel(at: source)
        }
        defer { if compiled != source { try? FileManager.default.removeItem(at: compiled) } }
        let model = directory.appending(path: "HTDemucsCore.mlmodelc")
        try FileManager.default.copyItem(at: compiled, to: model)
        let separator = try await StemSeparator(compiledModelURL: model, computeUnits: .cpuAndGPU)
        let count = 10 * 44_100
        let left = (0..<count).map { Float(0.2 * sin(2 * Double.pi * 220 * Double($0) / 44_100)) }
        let right = (0..<count).map { Float(0.1 * sin(2 * Double.pi * 997 * Double($0) / 44_100 + 0.3)) }
        let expected = try await separator.separate(left: left, right: right)
        let stream = StemStream(sampleRate: 44_100) {
            try await separator.separateSegment(left: $0.left, right: $0.right)
        }
        var outputs: [StemStreamOutput] = []
        for offset in Swift.stride(from: 0, to: count, by: 8_191) {
            let end = min(count, offset + 8_191)
            outputs += try await stream.append(
                StereoStem(left: Array(left[offset..<end]), right: Array(right[offset..<end])),
                at: offset, endOfInput: end == count
            )
        }
        let sources = [expected.drums, expected.bass, expected.other, expected.vocals]
        for (index, reference) in sources.enumerated() {
            let actual = outputs.map { [$0.mix.drums, $0.mix.bass, $0.mix.other, $0.mix.vocals][index] }
            let actualLeft = actual.flatMap(\.left)
            let actualRight = actual.flatMap(\.right)
            #expect(actualLeft.count == count)
            #expect(actualRight.count == count)
            #expect(zip(actualLeft, reference.left).allSatisfy { abs($0 - $1) < 1e-4 })
            #expect(zip(actualRight, reference.right).allSatisfy { abs($0 - $1) < 1e-4 })
        }
    }

    private func silence(_ count: Int) -> StereoStem {
        StereoStem(left: [Float](repeating: 0, count: count), right: [Float](repeating: 0, count: count))
    }

    private static var modelURL: URL? {
        guard let path = ProcessInfo.processInfo.environment["STEMS_MODEL_PATH"], !path.isEmpty else { return nil }
        let url = URL(filePath: path)
        guard ["mlpackage", "mlmodelc"].contains(url.pathExtension),
            FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        else { return nil }
        return url
    }
}

private actor StemStreamCounter {
    private(set) var count = 0

    func separate() -> StemMix {
        count += 1
        let source = StereoStem(
            left: [Float](repeating: Float(count), count: StemSegmentPlan.segmentLength),
            right: [Float](repeating: Float(count), count: StemSegmentPlan.segmentLength)
        )
        return StemMix(drums: source, bass: source, other: source, vocals: source)
    }
}

func stemStreamIdentity(_ samples: StereoStem) async throws -> StemMix {
    let zero = StereoStem(
        left: [Float](repeating: 0, count: samples.left.count), right: [Float](repeating: 0, count: samples.right.count)
    )
    return StemMix(drums: zero, bass: zero, other: zero, vocals: samples)
}
