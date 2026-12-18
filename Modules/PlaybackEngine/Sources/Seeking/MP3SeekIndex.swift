struct MP3SeekIndex: Sendable {
    struct Jump: Sendable {
        let offset: Int64
        let encodedSample: Int64
    }

    let audioStart: Int64
    let encoderDelay: Int64
    let encoderPadding: Int64
    let samplesPerFrame: Int64
    let hasGaplessInfo: Bool
    let isVariableBitRate: Bool

    private let format: Header
    private let audioEnd: Int64
    private let streamStart: Int64
    private let streamLength: Int64
    private let frameCount: Int64
    private let averageFrameLength: Double
    private let tableOfContents: [UInt8]?

    private static let scanLimit = 16_384
    private static let scanRadius: Int64 = 8_192
    private static let maximumFrameLength = 4_096

    static func hasFrameHeader(_ bytes: [UInt8]) -> Bool {
        Header(bytes, at: 0) != nil
    }

    static func parse(
        source: any ByteSource,
        fileLength: Int64,
        playableLength: Int64
    ) throws -> MP3SeekIndex? {
        guard fileLength >= 8 else { return nil }
        let searchStart = try id3End(source: source, fileLength: fileLength)
        guard searchStart < fileLength else { return nil }
        let readCount = Int(
            min(
                fileLength - searchStart,
                Int64(scanLimit + maximumFrameLength + 4)
            ))
        let bytes = try seekingBytes(from: source, offset: searchStart, count: readCount)
        guard let first = firstFrame(in: bytes, before: scanLimit) else { return nil }
        let firstOffset = searchStart + Int64(first.index)
        let metadata = try xing(in: bytes, at: first.index, header: first.header)
        let audioIndex = first.index + (metadata == nil ? 0 : first.header.frameLength)
        let audioStart = searchStart + Int64(audioIndex)
        guard let audioHeader = Header(bytes, at: audioIndex),
            audioHeader.matches(first.header)
        else {
            throw SeekingFailure.invalidData
        }

        var audioEnd = fileLength
        if let byteCount = metadata?.byteCount {
            guard byteCount > Int64(metadata == nil ? 0 : first.header.frameLength),
                let declaredEnd = adding(firstOffset, byteCount)
            else {
                throw SeekingFailure.invalidData
            }
            audioEnd = min(fileLength, declaredEnd)
        }
        guard audioEnd > audioStart else { throw SeekingFailure.unexpectedEnd }

        var variableBitRate = metadata?.variableBitRate ?? false
        var inspectionIndex = audioIndex
        var inspectedFrames = 0
        while inspectedFrames < 64,
            let header = Header(bytes, at: inspectionIndex),
            header.matches(audioHeader)
        {
            if header.bitrate != audioHeader.bitrate { variableBitRate = true }
            inspectionIndex += header.frameLength
            inspectedFrames += 1
        }

        var delay = metadata?.delay ?? 0
        var padding = metadata?.padding ?? 0
        var gapless = metadata?.hasGaplessInfo ?? false
        let fallbackSamples = saturatedAdd(max(0, playableLength), delay + padding)
        let rationalLength = Double(audioHeader.frameLengthNumerator) / Double(audioHeader.sampleRate)
        let fallbackFrames: Int64
        if fallbackSamples > 0 {
            fallbackFrames =
                fallbackSamples / audioHeader.samplesPerFrame
                + (fallbackSamples % audioHeader.samplesPerFrame == 0 ? 0 : 1)
        } else {
            fallbackFrames = max(
                1,
                boundedInteger(
                    Double(audioEnd - audioStart) / rationalLength,
                    limit: Int64.max
                ))
        }
        let frameCount = metadata?.frameCount ?? fallbackFrames
        if gapless, delay + padding >= saturatedMultiply(frameCount, audioHeader.samplesPerFrame) {
            delay = 0
            padding = 0
            gapless = false
        }

        var averageLength = rationalLength
        // A declared stream size accounts for the encoder's actual padding cadence.
        // It must still agree with the integral frame size and its one padding byte.
        if !variableBitRate, metadata?.frameCount != nil, metadata?.byteCount != nil {
            let measuredLength = Double(audioEnd - audioStart) / Double(frameCount)
            let integralLength = Double(audioHeader.frameLengthNumerator / audioHeader.sampleRate)
            if measuredLength >= integralLength, measuredLength <= integralLength + 1 {
                averageLength = measuredLength
            }
        }

        return MP3SeekIndex(
            audioStart: audioStart,
            encoderDelay: delay,
            encoderPadding: padding,
            samplesPerFrame: audioHeader.samplesPerFrame,
            hasGaplessInfo: gapless,
            isVariableBitRate: variableBitRate,
            format: audioHeader,
            audioEnd: audioEnd,
            streamStart: firstOffset,
            streamLength: audioEnd - firstOffset,
            frameCount: max(1, frameCount),
            averageFrameLength: averageLength,
            tableOfContents: metadata?.tableOfContents
        )
    }

    func byteOffset(for sample: Int64) -> Int64 {
        estimatedOffset(frame: targetFrame(for: sample))
    }

    func jump(to sample: Int64, source: any ByteSource) throws -> Jump {
        let target = targetFrame(for: sample)
        guard target > 2 else { return Jump(offset: audioStart, encodedSample: 0) }
        let desired = target - 2
        let center = estimatedOffset(frame: isVariableBitRate ? target : desired)
        let start = max(audioStart, center > Self.scanRadius ? center - Self.scanRadius : 0)
        let end = min(
            audioEnd,
            Self.saturatedAdd(
                center,
                Self.scanRadius + Int64(Self.maximumFrameLength) + 4
            ))
        let bytes = try seekingBytes(from: source, offset: start, count: Int(end - start))
        let frames = pairedFrames(in: bytes, startingAt: start)
        guard !frames.isEmpty else { throw SeekingFailure.frameNotFound }

        if !isVariableBitRate {
            var best: (frame: Frame, ordinal: Int64)?
            for frame in frames {
                // Rounding at a validated header avoids accumulating a whole-frame
                // error from treating every padded or unpadded frame as identical.
                let ordinal = Self.boundedInteger(
                    (Double(frame.offset - audioStart) / averageFrameLength).rounded(),
                    limit: frameCount - 1
                )
                if ordinal <= desired,
                    best == nil || ordinal > best!.ordinal
                        || (ordinal == best!.ordinal && frame.offset > best!.frame.offset)
                {
                    best = (frame, ordinal)
                }
            }
            guard let best else { throw SeekingFailure.frameNotFound }
            return Jump(
                offset: best.frame.offset,
                encodedSample: Self.saturatedMultiply(best.ordinal, samplesPerFrame)
            )
        }

        var anchor = 0
        for index in frames.indices where frames[index].offset <= center { anchor = index }
        var selected = anchor
        var earlierFrames: Int64 = 0
        while earlierFrames < 2, selected > 0 {
            let previous = frames[selected - 1]
            guard previous.offset + Int64(previous.header.frameLength) == frames[selected].offset else {
                break
            }
            selected -= 1
            earlierFrames += 1
        }
        if frames[selected].offset == audioStart {
            return Jump(offset: audioStart, encodedSample: 0)
        }
        guard earlierFrames == 2 else { throw SeekingFailure.frameNotFound }
        // A TOC (or byte proportion) cannot establish an exact VBR timestamp.
        // This sample position is approximate until a full frame index exists.
        return Jump(
            offset: frames[selected].offset,
            encodedSample: Self.saturatedMultiply(max(0, target - earlierFrames), samplesPerFrame)
        )
    }

    private func targetFrame(for sample: Int64) -> Int64 {
        min(frameCount - 1, Self.saturatedAdd(max(0, sample), encoderDelay) / samplesPerFrame)
    }

    private func estimatedOffset(frame: Int64) -> Int64 {
        let position: Double
        if !isVariableBitRate {
            position = Double(audioStart) + Double(frame) * averageFrameLength
        } else if let toc = tableOfContents {
            let percentage = min(100, max(0, Double(frame) * 100 / Double(frameCount)))
            let index = min(99, Int(percentage))
            let lower = Double(toc[index])
            let upper = index == 99 ? 256 : Double(toc[index + 1])
            let fraction = (lower + (upper - lower) * (percentage - Double(index))) / 256
            position = Double(streamStart) + Double(streamLength) * fraction
        } else {
            position =
                Double(audioStart)
                + Double(audioEnd - audioStart) * Double(frame) / Double(frameCount)
        }
        return max(audioStart, Self.boundedInteger(position, limit: audioEnd - 1))
    }

    private func pairedFrames(in bytes: [UInt8], startingAt offset: Int64) -> [Frame] {
        guard bytes.count >= 8 else { return [] }
        var result: [Frame] = []
        for index in 0...(bytes.count - 4) {
            guard let header = Header(bytes, at: index), header.matches(format),
                isVariableBitRate || header.bitrate == format.bitrate,
                let next = Header(bytes, at: index + header.frameLength),
                next.matches(header),
                isVariableBitRate || next.bitrate == format.bitrate
            else { continue }
            result.append(Frame(offset: offset + Int64(index), header: header))
        }
        return result
    }

    private static func id3End(source: any ByteSource, fileLength: Int64) throws -> Int64 {
        let bytes = try seekingBytes(from: source, offset: 0, count: Int(min(10, fileLength)))
        guard bytes.count >= 3, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else {
            return 0
        }
        guard bytes.count == 10, (2...4).contains(bytes[3]), bytes[4] != 0xFF,
            bytes[6...9].allSatisfy({ $0 < 0x80 })
        else {
            throw SeekingFailure.invalidData
        }
        var size: Int64 = 0
        for byte in bytes[6...9] { size = (size << 7) | Int64(byte) }
        let footer: Int64 = bytes[3] == 4 && bytes[5] & 0x10 != 0 ? 10 : 0
        guard let end = adding(size, 10 + footer), end <= fileLength else {
            throw SeekingFailure.unexpectedEnd
        }
        return end
    }

    private static func firstFrame(in bytes: [UInt8], before limit: Int) -> (index: Int, header: Header)? {
        guard bytes.count >= 8 else { return nil }
        for index in 0..<min(limit, bytes.count - 3) {
            guard let header = Header(bytes, at: index),
                let next = Header(bytes, at: index + header.frameLength),
                header.matches(next)
            else { continue }
            return (index, header)
        }
        return nil
    }

    private static func xing(in bytes: [UInt8], at frame: Int, header: Header) throws -> Metadata? {
        let tag = frame + 4 + header.crcLength + header.sideInfoLength
        let frameEnd = frame + header.frameLength
        guard tag + 4 <= min(bytes.count, frameEnd) else { return nil }
        let isXing = Array(bytes[tag..<(tag + 4)]) == [0x58, 0x69, 0x6E, 0x67]
        let isInfo = Array(bytes[tag..<(tag + 4)]) == [0x49, 0x6E, 0x66, 0x6F]
        guard isXing || isInfo else { return nil }
        guard tag + 8 <= min(bytes.count, frameEnd) else { throw SeekingFailure.invalidData }
        let flags = uint32(bytes, at: tag + 4)
        var cursor = tag + 8
        func field(_ count: Int) throws -> Int {
            guard count <= frameEnd - cursor, count <= bytes.count - cursor else {
                throw SeekingFailure.invalidData
            }
            let start = cursor
            cursor += count
            return start
        }
        var frames: Int64?
        var byteCount: Int64?
        var toc: [UInt8]?
        if flags & 1 != 0 {
            let value = uint32(bytes, at: try field(4))
            if value > 0 { frames = Int64(value) }
        }
        if flags & 2 != 0 {
            let value = uint32(bytes, at: try field(4))
            if value > 0 { byteCount = Int64(value) }
        }
        if flags & 4 != 0 {
            let start = try field(100)
            let values = Array(bytes[start..<(start + 100)])
            if values.last! > values.first!,
                zip(values, values.dropFirst()).allSatisfy({ pair in pair.0 <= pair.1 })
            {
                toc = values
            }
        }
        if flags & 8 != 0 { _ = try field(4) }

        var delay: Int64 = 0
        var padding: Int64 = 0
        var gapless = false
        if cursor + 24 <= min(bytes.count, frameEnd),
            Array(bytes[cursor..<(cursor + 4)]) == [0x4C, 0x41, 0x4D, 0x45]
        {
            let first = Int64(bytes[cursor + 21])
            let middle = Int64(bytes[cursor + 22])
            let last = Int64(bytes[cursor + 23])
            delay = (first << 4) | (middle >> 4)
            padding = ((middle & 15) << 8) | last
            gapless = delay != 4095 || padding != 4095
            if !gapless {
                delay = 0
                padding = 0
            }
        }
        return Metadata(
            variableBitRate: isXing,
            frameCount: frames,
            byteCount: byteCount,
            tableOfContents: toc,
            delay: delay,
            padding: padding,
            hasGaplessInfo: gapless
        )
    }

    private static func uint32(_ bytes: [UInt8], at index: Int) -> UInt32 {
        UInt32(bytes[index]) << 24 | UInt32(bytes[index + 1]) << 16
            | UInt32(bytes[index + 2]) << 8 | UInt32(bytes[index + 3])
    }

    private static func adding(_ left: Int64, _ right: Int64) -> Int64? {
        let (value, overflow) = left.addingReportingOverflow(right)
        return overflow ? nil : value
    }

    private static func saturatedAdd(_ left: Int64, _ right: Int64) -> Int64 {
        adding(left, right) ?? Int64.max
    }

    private static func saturatedMultiply(_ left: Int64, _ right: Int64) -> Int64 {
        let (value, overflow) = left.multipliedReportingOverflow(by: right)
        return overflow ? Int64.max : value
    }

    private static func boundedInteger(_ value: Double, limit: Int64) -> Int64 {
        guard value.isFinite, value > 0 else { return 0 }
        if value >= Double(limit) { return limit }
        return Int64(value)
    }

    private struct Frame: Sendable {
        let offset: Int64
        let header: Header
    }

    private struct Metadata: Sendable {
        let variableBitRate: Bool
        let frameCount: Int64?
        let byteCount: Int64?
        let tableOfContents: [UInt8]?
        let delay: Int64
        let padding: Int64
        let hasGaplessInfo: Bool
    }

    private struct Header: Sendable {
        let version: Int
        let bitrate: Int
        let sampleRate: Int
        let channelMode: Int
        let frameLength: Int
        let frameLengthNumerator: Int
        let samplesPerFrame: Int64
        let crcLength: Int
        let sideInfoLength: Int

        init?(_ bytes: [UInt8], at index: Int) {
            guard index >= 0, index <= bytes.count - 4,
                bytes[index] == 0xFF, bytes[index + 1] & 0xE0 == 0xE0
            else { return nil }
            let version = Int((bytes[index + 1] >> 3) & 3)
            let layer = (bytes[index + 1] >> 1) & 3
            let bitrateIndex = Int(bytes[index + 2] >> 4)
            let rateIndex = Int((bytes[index + 2] >> 2) & 3)
            guard version != 1, layer == 1, (1...14).contains(bitrateIndex), rateIndex < 3 else {
                return nil
            }
            let rates = [44_100, 48_000, 32_000]
            let bitrates =
                version == 3
                ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
                : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
            self.version = version
            bitrate = bitrates[bitrateIndex]
            sampleRate = rates[rateIndex] / (version == 3 ? 1 : version == 2 ? 2 : 4)
            channelMode = Int(bytes[index + 3] >> 6)
            frameLengthNumerator = (version == 3 ? 144_000 : 72_000) * bitrate
            frameLength = frameLengthNumerator / sampleRate + Int((bytes[index + 2] >> 1) & 1)
            samplesPerFrame = version == 3 ? 1_152 : 576
            crcLength = bytes[index + 1] & 1 == 0 ? 2 : 0
            sideInfoLength =
                version == 3
                ? (channelMode == 3 ? 17 : 32)
                : (channelMode == 3 ? 9 : 17)
            guard frameLength >= 4 + crcLength + sideInfoLength,
                frameLength <= MP3SeekIndex.maximumFrameLength
            else { return nil }
        }

        func matches(_ other: Header) -> Bool {
            version == other.version && sampleRate == other.sampleRate && channelMode == other.channelMode
        }
    }
}
