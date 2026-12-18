import Foundation

/// Random-access encoded audio bytes. Reads may block and belong on a decoding thread.
public protocol ByteSource: AnyObject, Sendable {
    /// Reads up to `count` bytes at `offset`, returning fewer only at the end of the source.
    func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int
    /// Total encoded length in bytes.
    func length() throws -> Int64
}

extension StreamCache: ByteSource {}

enum SeekingFailure: Error {
    case invalidData
    case frameNotFound
    case unexpectedEnd
}

func seekingBytes(from source: any ByteSource, offset: Int64, count: Int) throws -> [UInt8] {
    guard offset >= 0, count >= 0 else { throw SeekingFailure.invalidData }
    guard count > 0 else { return [] }
    var bytes = [UInt8](repeating: 0, count: count)
    let received = try bytes.withUnsafeMutableBytes {
        try source.read(into: $0.baseAddress!, offset: offset, count: count)
    }
    guard received >= 0, received <= count else { throw SeekingFailure.invalidData }
    bytes.removeLast(count - received)
    return bytes
}

/// Presents an optional file header followed by a suffix of the original encoded file.
final class SeekingByteSlice: ByteSource {
    private let source: any ByteSource
    private let prefix: [UInt8]
    private let start: Int64
    private let byteCount: Int64

    init(source: any ByteSource, prefix: [UInt8] = [], start: Int64, fileLength: Int64) {
        self.source = source
        self.prefix = prefix
        self.start = start
        byteCount = Int64(prefix.count) + fileLength - start
    }

    func length() throws -> Int64 { byteCount }

    func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int {
        guard offset >= 0, count >= 0 else { throw SeekingFailure.invalidData }
        guard offset < byteCount, count > 0 else { return 0 }
        let wanted = Int(min(Int64(count), byteCount - offset))
        let headerCount = Int64(prefix.count)
        let copied = offset < headerCount ? min(wanted, Int(headerCount - offset)) : 0
        if copied > 0 {
            prefix.withUnsafeBytes {
                buffer.copyMemory(from: $0.baseAddress!.advanced(by: Int(offset)), byteCount: copied)
            }
        }
        guard copied < wanted else { return copied }
        let suffixOffset = start + offset + Int64(copied) - headerCount
        return copied
            + (try source.read(
                into: buffer.advanced(by: copied), offset: suffixOffset, count: wanted - copied
            ))
    }
}

/// Reads through the cache, which also knows exactly which byte ranges are downloaded.
final class SeekingCacheBytes: ByteSource {
    let cache: StreamCache

    init(cache: StreamCache) { self.cache = cache }

    func length() throws -> Int64 { try cache.length() }

    func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int {
        try cache.read(into: buffer, offset: offset, count: count)
    }

    func contains(_ range: Range<Int64>, fileLength: Int64) -> Bool {
        cache.isCached(range)
    }
}
