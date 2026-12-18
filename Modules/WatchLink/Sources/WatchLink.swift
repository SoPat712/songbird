import Foundation

/// What the iPhone and the Watch app say to each other. The iPhone does all networking and playback; the Watch
/// asks for pages, lyrics and covers, sends commands, and follows the state the iPhone publishes on changes.
public enum WatchLink {
    /// Bumped when a change can't be read by the other side's older build.
    public static let version: UInt8 = 1
    /// The application context key holding the latest `WatchPhoneState`.
    public static let stateKey = "state"
    /// WatchConnectivity refuses payloads near 64 KB; every message stays well under that.
    public static let messageBudget = 48 * 1_024
    /// List covers, about twice the Watch's point size.
    public static let rowArtworkPixels = 80
    /// The cover beside a song without timed lyrics.
    public static let largeArtworkPixels = 160
    /// Songs the state carries after the current one.
    public static let upNextLimit = 25
    /// Rows in one browse reply.
    public static let pageSize = 40
}

public enum WatchWireError: Error, Equatable, Sendable {
    /// The other side runs a build with a different protocol version.
    case unsupportedVersion(UInt8)
    case malformed
}

/// Encodes every message as a binary property list (covers stay raw bytes, repeated keys are stored once),
/// compressed when that's smaller, behind one header byte carrying the protocol version.
public enum WatchWire {
    private enum Format: UInt8 {
        case plist = 0
        case compressed = 1
    }

    /// Payloads smaller than this aren't worth compressing.
    private static let compressionThreshold = 512

    public static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let plist = try encoder.encode(value)
        if plist.count >= compressionThreshold,
            let compressed = try? (plist as NSData).compressed(using: .lzfse) as Data,
            compressed.count < plist.count
        {
            return header(.compressed) + compressed
        }
        return header(.plist) + plist
    }

    public static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        guard let first = data.first else { throw WatchWireError.malformed }
        guard first >> 4 == WatchLink.version else { throw WatchWireError.unsupportedVersion(first >> 4) }
        let body = data.dropFirst()
        let plist: Data
        switch Format(rawValue: first & 0x0F) {
        case .plist?:
            plist = Data(body)
        case .compressed?:
            guard let expanded = try? (Data(body) as NSData).decompressed(using: .lzfse) as Data else {
                throw WatchWireError.malformed
            }
            plist = expanded
        case nil:
            throw WatchWireError.malformed
        }
        return try PropertyListDecoder().decode(type, from: plist)
    }

    private static func header(_ format: Format) -> Data {
        Data([WatchLink.version << 4 | format.rawValue])
    }
}
