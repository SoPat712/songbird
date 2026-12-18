import AVFAudio
import AudioToolbox
import Foundation
import Testing

@testable import PlaybackEngine

struct ProgressivePacketStoreTests {
    @Test(arguments: [false, true])
    func descriptionsPastTheRunsBytesAreRejectedBeforeConversion(keepsFile: Bool) throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ProgressivePacketStore(file: keepsFile ? directory.appending(path: "Stored packets.mp3") : nil)
        defer { store.close() }
        let buffer = packets(format: try format())
        buffer.packetDescriptions![1].mStartOffset = 5
        var reachedConverter = false
        do {
            try store.append(buffer, encodedStart: 0)
            _ = try store.packets(at: 0, format: buffer.format)
            reachedConverter = true
            Issue.record("An invalid run must fail before it can supply converter input")
        } catch let error as ProgressiveDecoder.Failure {
            guard case .decode = error else {
                Issue.record("Expected a decoding failure, got \(error)")
                return
            }
        }
        #expect(!reachedConverter)
        #expect(store.runs.isEmpty)
    }

    @Test func anInMemoryRunIsValidatedAgainAndHandedOverOnlyOnce() throws {
        let store = try ProgressivePacketStore(file: nil)
        defer { store.close() }
        let format = try format()
        let buffer = packets(format: format)
        try store.append(buffer, encodedStart: 0)
        buffer.packetDescriptions![1].mDataByteSize = 5
        #expect(throws: ProgressiveDecoder.Failure.self) { try store.packets(at: 0, format: format) }
        buffer.packetDescriptions![1].mDataByteSize = 4
        let supplied = try store.packets(at: 0, format: format)
        #expect(supplied === buffer)
        #expect(throws: ProgressiveDecoder.Failure.self) { try store.packets(at: 0, format: format) }
    }

    @Test func fileRunsKeepOffsetsRelativeToTheirOwnBytes() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ProgressivePacketStore(file: directory.appending(path: "Stored packets.mp3"))
        defer { store.close() }
        let format = try format()
        try store.writeHeader(Data([9, 8, 7]))
        let first = packets(format: format)
        try store.append(first, encodedStart: 0)
        let second = packets(format: format)
        second.data.storeBytes(of: UInt8(42), as: UInt8.self)
        try store.append(second, encodedStart: 2304)
        for index in 0..<2 {
            let supplied = try store.packets(at: index, format: format)
            let expected = index == 0 ? first : second
            #expect(Data(bytes: supplied.data, count: Int(supplied.byteLength)) == Data(bytes: expected.data, count: 8))
            #expect(supplied.packetCount == 2)
            #expect(supplied.packetCount <= supplied.packetCapacity)
            #expect(supplied.maximumPacketSize >= 4)
            #expect(supplied.packetDescriptions![0].mStartOffset == 0)
            #expect(supplied.packetDescriptions![1].mStartOffset == 4)
        }
    }

    @Test func everySuppliedBufferSurvivesTheCallAndTheCallThatRequestsItsReplacement() throws {
        let format = try format()
        var inputs: ProgressiveConverterInputs? = ProgressiveConverterInputs()
        weak var first: AVAudioCompressedBuffer?
        weak var second: AVAudioCompressedBuffer?
        weak var replacement: AVAudioCompressedBuffer?
        autoreleasepool {
            inputs!.withBuffers { retain in
                autoreleasepool {
                    let buffer = packets(format: format)
                    first = buffer
                    retain(buffer)
                }
                autoreleasepool {
                    let buffer = packets(format: format)
                    second = buffer
                    retain(buffer)
                }
                #expect(first != nil)
                #expect(second != nil)
            }
        }
        #expect(first != nil)
        #expect(second != nil)
        inputs!.withBuffers { _ in
            #expect(first != nil)
            #expect(second != nil)
        }
        autoreleasepool {
            inputs!.withBuffers { retain in
                autoreleasepool {
                    let buffer = packets(format: format)
                    replacement = buffer
                    retain(buffer)
                }
                #expect(first != nil)
                #expect(second != nil)
            }
        }
        #expect(first == nil)
        #expect(second == nil)
        #expect(replacement != nil)
        inputs = nil
        #expect(replacement == nil)
    }

    private func packets(format: AVAudioFormat) -> AVAudioCompressedBuffer {
        let buffer = AVAudioCompressedBuffer(format: format, packetCapacity: 2, maximumPacketSize: 4)
        buffer.data.initializeMemory(as: UInt8.self, repeating: 1, count: 8)
        buffer.packetDescriptions![0] = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: 4)
        buffer.packetDescriptions![1] = AudioStreamPacketDescription(
            mStartOffset: 4, mVariableFramesInPacket: 0, mDataByteSize: 4)
        buffer.byteLength = 8
        buffer.packetCount = 2
        return buffer
    }

    private func format() throws -> AVAudioFormat {
        var description = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatMPEGLayer3, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1152, mBytesPerFrame: 0,
            mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0
        )
        return try #require(AVAudioFormat(streamDescription: &description))
    }

    private func directory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Packet store \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
