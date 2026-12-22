import Foundation

struct FLACSeekIndex: Sendable {
    struct Point: Sendable {
        let sample: Int64
        let offset: Int64
    }

    struct Frame: Sendable {
        let offset: Int64
        let sample: Int64
        let blockSize: Int
    }

    let audioStart: Int64
    let totalSamples: Int64
    let minimumBlockSize: Int
    let maximumBlockSize: Int
    let maximumFrameSize: Int
    let sampleRate: Int
    let channels: Int
    let bitsPerSample: Int
    private let streamInfo: [UInt8]
    private let points: [Point]
    private let fileLength: Int64

    static func parse(source: any ByteSource, fileLength: Int64) throws -> FLACSeekIndex? {
        guard try seekingBytes(from: source, offset: 0, count: 4) == Array("fLaC".utf8) else { return nil }
        var offset: Int64 = 4
        var info: [UInt8]?
        var points: [Point] = []
        while offset <= fileLength - 4 {
            let header = try seekingBytes(from: source, offset: offset, count: 4)
            guard header.count == 4 else { throw SeekingFailure.unexpectedEnd }
            let kind = header[0] & 0x7f
            let size = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            let body = offset + 4
            guard Int64(size) <= fileLength - body else { throw SeekingFailure.invalidData }
            if offset == 4, kind != 0 { throw SeekingFailure.invalidData }
            if kind == 0 {
                guard info == nil, size == 34 else { throw SeekingFailure.invalidData }
                info = try seekingBytes(from: source, offset: body, count: size)
            } else if kind == 3 {
                guard size.isMultiple(of: 18) else { throw SeekingFailure.invalidData }
                let bytes = try seekingBytes(from: source, offset: body, count: size)
                guard bytes.count == size else { throw SeekingFailure.unexpectedEnd }
                for index in stride(from: 0, to: size, by: 18) {
                    let sample = unsigned(bytes, at: index, count: 8)
                    let position = unsigned(bytes, at: index + 8, count: 8)
                    if sample == UInt64.max { continue }
                    guard sample <= UInt64(Int64.max), position <= UInt64(Int64.max) else {
                        throw SeekingFailure.invalidData
                    }
                    points.append(Point(sample: Int64(sample), offset: Int64(position)))
                }
            }
            offset = body + Int64(size)
            if header[0] & 0x80 != 0 {
                guard let info, info.count == 34, offset < fileLength else {
                    throw SeekingFailure.invalidData
                }
                let minimum = Int(unsigned(info, at: 0, count: 2))
                let maximum = Int(unsigned(info, at: 2, count: 2))
                let packed = unsigned(info, at: 10, count: 8)
                let rate = Int(packed >> 44)
                let channels = Int((packed >> 41) & 7) + 1
                let bits = Int((packed >> 36) & 31) + 1
                let samples = Int64(packed & 0x0f_ffff_ffff)
                guard minimum >= 16, maximum >= minimum, rate > 0, bits >= 4 else {
                    throw SeekingFailure.invalidData
                }
                let validPoints = points.filter {
                    $0.offset < fileLength - offset && (samples == 0 || $0.sample < samples)
                }.sorted { $0.sample < $1.sample }
                return FLACSeekIndex(
                    audioStart: offset, totalSamples: samples,
                    minimumBlockSize: minimum, maximumBlockSize: maximum,
                    maximumFrameSize: Int(unsigned(info, at: 7, count: 3)),
                    sampleRate: rate, channels: channels, bitsPerSample: bits,
                    streamInfo: info, points: validPoints, fileLength: fileLength
                )
            }
        }
        throw SeekingFailure.invalidData
    }

    var virtualHeader: [UInt8] {
        var info = streamInfo
        // A suffix has an unknown length and no whole-stream checksum.
        info[13] &= 0xf0
        for index in 14..<34 { info[index] = 0 }
        return Array("fLaC".utf8) + [0x80, 0, 0, 34] + info
    }

    func byteOffset(for sample: Int64) -> Int64 {
        guard totalSamples > 0 else { return audioStart }
        let fraction = min(1, max(0, Double(sample) / Double(totalSamples)))
        return audioStart + Int64(Double(fileLength - audioStart) * fraction)
    }

    func cachedByteLimit(for sample: Int64) -> Int64 {
        if let next = points.first(where: { $0.sample > sample }) { return audioStart + next.offset }
        guard minimumBlockSize == maximumBlockSize, maximumFrameSize > 0 else { return fileLength }
        let frames = sample / Int64(maximumBlockSize) + 1
        let (size, overflow) = frames.multipliedReportingOverflow(by: Int64(maximumFrameSize))
        return overflow ? fileLength : audioStart + min(fileLength - audioStart, size)
    }

    func jump(to sample: Int64, source: any ByteSource) throws -> Frame {
        let rawFrameSize = maximumBlockSize * channels * ((bitsPerSample + 7) / 8) + 32
        let frameBytes: Int64
        if maximumFrameSize > 0 {
            frameBytes = Int64(maximumFrameSize)
        } else if let next = try findFrame(from: audioStart + 1, source: source) {
            // Some encoders leave frame sizes unknown; sample the first frame instead.
            frameBytes = next.offset - audioStart
        } else {
            frameBytes = Int64(rawFrameSize)
        }
        let margin = frameBytes * 2
        let point = points.last { $0.sample <= sample }
        let estimate =
            point.map { audioStart + $0.offset }
            ?? max(audioStart, byteOffset(for: sample) - margin)
        let estimatedFrame = try findFrame(from: estimate, source: source)
        if let frame = estimatedFrame, frame.sample <= sample {
            return frame
        }

        guard var lower = try findFrame(from: audioStart, source: source), lower.sample <= sample else {
            throw SeekingFailure.frameNotFound
        }
        // A proportional estimate can overshoot by most of the file when compression varies.
        // Keep a verified preceding frame and bisect the byte range whose next frame is later.
        var upper = estimatedFrame?.offset ?? fileLength
        while upper - lower.offset > 1 {
            if sample < lower.sample + Int64(lower.blockSize) { return lower }
            let probe = lower.offset + (upper - lower.offset) / 2
            if let frame = try findFrame(from: probe, source: source), frame.sample <= sample {
                lower = frame
            } else {
                upper = probe
            }
        }
        guard sample < lower.sample + Int64(lower.blockSize) else { throw SeekingFailure.frameNotFound }
        return lower
    }

    /// Where the file's audio actually ends, in samples: past the last run of frames found near its
    /// end, each following the one before. It tells how much a FLAC written while streaming (which
    /// declares no length) holds, and how much of a cut-off file is there.
    func lastFrameEnd(source: any ByteSource) throws -> Int64? {
        let window = Int64(max(64 * 1024, 4 * maximumFrameSize))
        let start = max(audioStart, fileLength - window)
        let bytes = try seekingBytes(from: source, offset: start, count: Int(fileLength - start))
        // Chains of frames that follow one another, by the sample each expects next. A false sync
        // in the compressed data starts a chain of its own that nothing follows.
        var chains: [Int64: (frames: Int, end: Int64)] = [:]
        var best: (frames: Int, end: Int64)?
        for index in bytes.indices where bytes[index] == 0xff {
            guard let header = frameHeader(bytes, at: index) else { continue }
            let end = header.sample + Int64(header.blockSize)
            let frames = (chains.removeValue(forKey: header.sample)?.frames ?? 0) + 1
            chains[end] = (frames, end)
            if best.map({ frames > $0.frames || (frames == $0.frames && end > $0.end) }) ?? true {
                best = (frames, end)
            }
        }
        return best?.end
    }

    /// The first undamaged frame at or after `sample`, however far past a damaged stretch it is.
    func soundFrame(reaching sample: Int64, source: any ByteSource) throws -> Frame? {
        // The bytes up to `lower` hold only earlier frames; the search goes on from there one frame at a time.
        var lower = points.last { $0.sample <= sample }.map { audioStart + $0.offset } ?? audioStart
        var upper = max(lower, byteOffset(for: sample))
        var probe = upper
        repeat {
            if let frame = try findFrame(from: probe, source: source, toEnd: true), frame.sample <= sample {
                lower = probe
            } else {
                upper = probe
            }
            probe = lower + (upper - lower) / 2
        } while upper - lower > 64 * 1024
        return try soundFrame(from: lower, reaching: sample, source: source)
    }

    /// The next undamaged frame after this one.
    func soundFrame(after frame: Frame, source: any ByteSource) throws -> Frame? {
        try soundFrame(from: frame.offset + 1, reaching: frame.sample + Int64(frame.blockSize), source: source)
    }

    private func soundFrame(from start: Int64, reaching sample: Int64, source: any ByteSource) throws -> Frame? {
        var offset = start
        while let frame = try findFrame(from: offset, source: source, toEnd: true) {
            offset = frame.offset + 1
            if frame.sample + Int64(frame.blockSize) > sample, try isSound(frame, source: source) { return frame }
        }
        return nil
    }

    /// Whether a frame arrived whole: the next one carries on where it ends, and its checksum fits. A stray sync
    /// pattern in damaged data fails the first, a single wrong byte the second. Core Audio passes over a damaged
    /// first frame without a word, which would play everything after it too early.
    func isSound(_ frame: Frame, source: any ByteSource) throws -> Bool {
        let end = frame.sample + Int64(frame.blockSize)
        // Nothing marks where the last frame ends; a tag can follow it.
        if end == totalSamples { return true }
        guard let next = try findFrame(from: frame.offset + 1, source: source), next.sample == end else { return false }
        let bytes = try seekingBytes(from: source, offset: frame.offset, count: Int(next.offset - frame.offset))
        // A frame ends with the checksum of what came before it, so the whole of it comes to zero.
        return bytes.reduce(UInt16(0)) { ($0 << 8) ^ Self.checksums[Int(UInt8($0 >> 8) ^ $1)] } == 0
    }

    /// FLAC's frame checksum (CRC-16, polynomial 0x8005) of each byte.
    private static let checksums: [UInt16] = (0..<256).map { byte in
        (0..<8).reduce(UInt16(byte) << 8) { value, _ in value & 0x8000 == 0 ? value << 1 : (value << 1) ^ 0x8005 }
    }

    private func findFrame(from offset: Int64, source: any ByteSource, toEnd: Bool = false) throws -> Frame? {
        let rawFrameSize = maximumBlockSize * channels * ((bitsPerSample + 7) / 8) + 32
        let scanLength = max(64 * 1024, 2 * max(maximumFrameSize, rawFrameSize))
        let end = toEnd ? fileLength : offset + min(Int64(scanLength), fileLength - offset)
        var cursor = offset
        while cursor < end {
            let count = Int(min(16 * 1024 + 16, fileLength - cursor, end - cursor + 16))
            let bytes = try seekingBytes(from: source, offset: cursor, count: count)
            guard bytes.count >= 6 else { return nil }
            let candidates = min(16 * 1024, bytes.count - 5)
            for index in 0..<candidates where bytes[index] == 0xff {
                if let header = frameHeader(bytes, at: index) {
                    return Frame(offset: cursor + Int64(index), sample: header.sample, blockSize: header.blockSize)
                }
            }
            cursor += Int64(candidates)
        }
        return nil
    }

    func frameHeader(_ bytes: [UInt8], at start: Int) -> (sample: Int64, blockSize: Int)? {
        guard start + 6 <= bytes.count, bytes[start + 1] & 0xfe == 0xf8,
            bytes[start + 3] & 1 == 0
        else { return nil }
        let blockCode = Int(bytes[start + 2] >> 4)
        let rateCode = Int(bytes[start + 2] & 15)
        let channelCode = Int(bytes[start + 3] >> 4)
        let depthCode = Int((bytes[start + 3] >> 1) & 7)
        let frameChannels = channelCode <= 7 ? channelCode + 1 : (channelCode <= 10 ? 2 : 0)
        let depths = [bitsPerSample, 8, 12, 0, 16, 20, 24, 32]
        guard frameChannels == channels, depths[depthCode] == bitsPerSample,
            blockCode != 0, rateCode != 15
        else { return nil }
        var cursor = start + 4
        guard let number = codedNumber(bytes, cursor: &cursor) else { return nil }

        func next(_ count: Int) -> Int? {
            guard cursor + count <= bytes.count else { return nil }
            let value = Int(Self.unsigned(bytes, at: cursor, count: count))
            cursor += count
            return value
        }

        let blockSize: Int
        switch blockCode {
        case 1: blockSize = 192
        case 2...5: blockSize = 576 << (blockCode - 2)
        case 6:
            guard let value = next(1) else { return nil }
            blockSize = value + 1
        case 7:
            guard let value = next(2) else { return nil }
            blockSize = value + 1
        default: blockSize = 256 << (blockCode - 8)
        }
        let rate: Int
        let rates = [
            sampleRate, 88_200, 176_400, 192_000, 8_000, 16_000, 22_050, 24_000,
            32_000, 44_100, 48_000, 96_000,
        ]
        if rateCode < rates.count {
            rate = rates[rateCode]
        } else {
            guard let value = next(rateCode == 12 ? 1 : 2) else { return nil }
            rate = value * (rateCode == 12 ? 1000 : (rateCode == 14 ? 10 : 1))
        }
        guard rate == sampleRate, blockSize <= maximumBlockSize, cursor < bytes.count else { return nil }
        var crc: UInt8 = 0
        for byte in bytes[start..<cursor] {
            crc ^= byte
            for _ in 0..<8 { crc = crc & 0x80 == 0 ? crc &<< 1 : (crc &<< 1) ^ 0x07 }
        }
        guard crc == bytes[cursor] else { return nil }
        let variable = bytes[start + 1] & 1 != 0
        guard variable || number <= 0x7fff_ffff else { return nil }
        // The final fixed-size frame may be short; its number still uses the nominal size.
        let sample = variable ? number : number * Int64(maximumBlockSize)
        guard totalSamples == 0 || sample < totalSamples else { return nil }
        if totalSamples > 0 {
            guard sample + Int64(blockSize) <= totalSamples,
                blockSize >= minimumBlockSize || sample + Int64(blockSize) == totalSamples
            else { return nil }
        }
        return (sample, blockSize)
    }

    private func codedNumber(_ bytes: [UInt8], cursor: inout Int) -> Int64? {
        guard cursor < bytes.count else { return nil }
        let first = bytes[cursor]
        cursor += 1
        if first < 0x80 { return Int64(first) }
        let count = (~first).leadingZeroBitCount
        guard (2...7).contains(count), cursor + count - 1 <= bytes.count else { return nil }
        var value = Int64(first & (0x7f >> count))
        for _ in 1..<count {
            let byte = bytes[cursor]
            cursor += 1
            guard byte & 0xc0 == 0x80 else { return nil }
            value = (value << 6) | Int64(byte & 0x3f)
        }
        let minimum: [Int64] = [0, 0, 0x80, 0x800, 0x1_0000, 0x20_0000, 0x400_0000, 0x8000_0000]
        guard value >= minimum[count], value <= 0x0f_ffff_ffff else { return nil }
        return value
    }

    private static func unsigned(_ bytes: [UInt8], at offset: Int, count: Int) -> UInt64 {
        bytes[offset..<(offset + count)].reduce(0) { ($0 << 8) | UInt64($1) }
    }
}
