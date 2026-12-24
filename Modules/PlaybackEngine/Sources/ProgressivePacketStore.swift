import AVFAudio
import AudioToolbox
import Foundation

/// The compressed packets of one stretch of a song. Without a file they're dropped once decoded;
/// with one they stay, so a seek inside them needs no request and the finished file can be cached.
// Used only while its stream's condition is locked.
final class ProgressivePacketStore {
    struct Run {
        let offset: Int64
        let byteCount: Int
        let packetCount: Int
        let descriptions: [AudioStreamPacketDescription]
        let maximumPacketSize: Int
        /// The first packet's frame in its piece, counting the encoder's priming.
        let encodedStart: AVAudioFramePosition
        var buffer: AVAudioCompressedBuffer?

        /// The run without its first packets.
        func dropping(_ packets: Int) -> Run {
            guard packets > 0, packets < packetCount else { return self }
            let start =
                descriptions.isEmpty
                ? Int64(packets * (byteCount / packetCount)) : descriptions[packets].mStartOffset
            let rest = descriptions.dropFirst(packets).map { packet in
                var packet = packet
                packet.mStartOffset -= start
                return packet
            }
            return Run(
                offset: offset + start, byteCount: byteCount - Int(start), packetCount: packetCount - packets,
                descriptions: rest, maximumPacketSize: maximumPacketSize, encodedStart: encodedStart, buffer: nil
            )
        }
    }

    let file: URL?
    private let handle: FileHandle?
    private(set) var runs: [Run] = []
    private var length: Int64 = 0

    init(file: URL?) throws {
        self.file = file
        guard let file else {
            handle = nil
            return
        }
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else {
            throw ProgressiveDecoder.Failure.decode("Could not create a file for the audio")
        }
        handle = try FileHandle(forUpdating: file)
    }

    func close(keepingFile: Bool = false) {
        try? handle?.close()
        if let file, !keepingFile { try? FileManager.default.removeItem(at: file) }
    }

    /// The response's bytes before its first packet, so the file opens like the server's own.
    func writeHeader(_ header: Data) throws {
        guard let handle, length == 0, !header.isEmpty else { return }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header)
        length = Int64(header.count)
    }

    func append(_ buffer: AVAudioCompressedBuffer, encodedStart: AVAudioFramePosition) throws {
        try Self.validate(buffer)
        let count = Int(buffer.packetCount)
        let descriptions = buffer.packetDescriptions.map { Array(UnsafeBufferPointer(start: $0, count: count)) } ?? []
        guard let handle else {
            runs.append(
                Run(
                    offset: 0, byteCount: Int(buffer.byteLength), packetCount: count, descriptions: descriptions,
                    maximumPacketSize: buffer.maximumPacketSize, encodedStart: encodedStart, buffer: buffer
                ))
            return
        }
        try handle.seek(toOffset: UInt64(length))
        try handle.write(contentsOf: Data(bytes: buffer.data, count: Int(buffer.byteLength)))
        runs.append(
            Run(
                offset: length, byteCount: Int(buffer.byteLength), packetCount: count, descriptions: descriptions,
                maximumPacketSize: buffer.maximumPacketSize, encodedStart: encodedStart, buffer: nil
            ))
        length += Int64(buffer.byteLength)
    }

    /// The last run in `range` that starts at or before an encoded frame.
    func run(containing frame: AVAudioFramePosition, in range: Range<Int>) -> Int {
        var low = range.lowerBound
        var high = range.upperBound
        while high - low > 1 {
            let middle = (low + high) / 2
            if runs[middle].encodedStart <= frame { low = middle } else { high = middle }
        }
        return low
    }

    /// The packet of a run that holds an encoded frame, or its last one, with the frame that packet starts at.
    func packet(
        containing frame: AVAudioFramePosition, inRun index: Int, packetFrames: AVAudioFramePosition
    ) -> (index: Int, start: AVAudioFramePosition) {
        let run = runs[index]
        var start = run.encodedStart
        for packet in 0..<run.packetCount - 1 {
            let frames = run.descriptions.isEmpty ? 0 : run.descriptions[packet].mVariableFramesInPacket
            let end = start + (frames > 0 ? AVAudioFramePosition(frames) : packetFrames)
            if frame < end { return (packet, start) }
            start = end
        }
        return (run.packetCount - 1, start)
    }

    /// A run's packets for the converter, from its `first` one on. Without a file, each run is handed over only once,
    /// and whole.
    func packets(at index: Int, from first: Int = 0, format: AVAudioFormat) throws -> AVAudioCompressedBuffer {
        guard runs.indices.contains(index) else {
            throw ProgressiveDecoder.Failure.decode("The stored audio has no packets at this position")
        }
        if let buffer = runs[index].buffer {
            guard buffer.format.isEqual(format) else {
                throw ProgressiveDecoder.Failure.decode("The stored audio has a different packet format")
            }
            try Self.validate(buffer)
            if handle == nil { runs[index].buffer = nil }
            return buffer
        }
        let run = runs[index].dropping(first)
        guard let handle else { throw ProgressiveDecoder.Failure.decode("The audio was already decoded") }
        try Self.validate(
            byteCount: run.byteCount, packetCount: run.packetCount, maximumPacketSize: run.maximumPacketSize,
            descriptions: run.descriptions, format: format
        )
        guard run.offset >= 0, run.offset <= length, Int64(run.byteCount) <= length - run.offset else {
            throw ProgressiveDecoder.Failure.decode("The stored audio has invalid byte offsets")
        }
        try handle.seek(toOffset: UInt64(run.offset))
        guard let data = try handle.read(upToCount: run.byteCount), data.count == run.byteCount else {
            throw ProgressiveDecoder.Failure.decode("The stored audio ended early")
        }
        let buffer = AVAudioCompressedBuffer(
            format: format, packetCapacity: AVAudioPacketCount(run.packetCount),
            maximumPacketSize: run.maximumPacketSize
        )
        guard data.count <= Int(buffer.byteCapacity), run.packetCount <= Int(buffer.packetCapacity) else {
            throw ProgressiveDecoder.Failure.decode("The stored audio exceeds its packet buffer")
        }
        data.copyBytes(to: buffer.data.assumingMemoryBound(to: UInt8.self), count: data.count)
        if let target = buffer.packetDescriptions {
            for (index, description) in run.descriptions.enumerated() { target[index] = description }
        }
        buffer.byteLength = UInt32(data.count)
        buffer.packetCount = AVAudioPacketCount(run.packetCount)
        try Self.validate(buffer)
        return buffer
    }

    private static func validate(_ buffer: AVAudioCompressedBuffer) throws {
        guard buffer.packetCount <= buffer.packetCapacity, buffer.byteLength <= buffer.byteCapacity else {
            throw ProgressiveDecoder.Failure.decode("The audio exceeds its packet buffer")
        }
        let descriptions =
            buffer.packetDescriptions.map {
                Array(UnsafeBufferPointer(start: $0, count: Int(buffer.packetCount)))
            } ?? []
        try validate(
            byteCount: Int(buffer.byteLength), packetCount: Int(buffer.packetCount),
            maximumPacketSize: buffer.maximumPacketSize, descriptions: descriptions, format: buffer.format
        )
    }

    private static func validate(
        byteCount: Int, packetCount: Int, maximumPacketSize: Int,
        descriptions: [AudioStreamPacketDescription], format: AVAudioFormat
    ) throws {
        guard packetCount > 0, byteCount > 0, maximumPacketSize > 0,
            packetCount <= Int(UInt32.max), maximumPacketSize <= Int(UInt32.max) / packetCount,
            byteCount <= packetCount * maximumPacketSize
        else {
            throw ProgressiveDecoder.Failure.decode("The stored audio has invalid packet sizes")
        }
        if format.streamDescription.pointee.mBytesPerPacket > 0 {
            let size = Int(format.streamDescription.pointee.mBytesPerPacket)
            guard size <= maximumPacketSize, byteCount == packetCount * size, descriptions.isEmpty else {
                throw ProgressiveDecoder.Failure.decode("The stored audio has invalid constant-size packets")
            }
        } else {
            guard descriptions.count == packetCount else {
                throw ProgressiveDecoder.Failure.decode("The stored audio is missing packet descriptions")
            }
            for packet in descriptions {
                guard packet.mStartOffset >= 0, packet.mStartOffset <= Int64(byteCount),
                    packet.mDataByteSize > 0, Int(packet.mDataByteSize) <= maximumPacketSize,
                    Int64(packet.mDataByteSize) <= Int64(byteCount) - packet.mStartOffset
                else {
                    throw ProgressiveDecoder.Failure.decode("The stored audio has invalid packet offsets")
                }
            }
        }
    }
}
