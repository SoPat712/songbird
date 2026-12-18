import Foundation
import PlaybackEngine

/// Which encoding of a song a cached file holds.
public enum SongCacheVariant: Hashable, Sendable {
    /// The server's own file.
    case original
    /// A server transcode in one container and bitrate.
    case transcode(container: String, bitrate: Int)

    /// The variant a network source plays. Session details like play session ids, device ids and
    /// tokens never take part, so every play of the same quality finds the same file.
    init(source: StreamSource, fallbackBitrate: Int? = nil) {
        switch source {
        case .file:
            self = .original
        case .transcode(let url, _, let container):
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let bits = query.first { $0.name.lowercased() == "audiobitrate" }?.value.flatMap(Int.init)
            let kilobits = query.first { $0.name.lowercased() == "maxbitrate" }?.value.flatMap(Int.init)
            let nativeBits = kilobits.flatMap { value -> Int? in
                let result = value.multipliedReportingOverflow(by: 1_000)
                return result.overflow ? nil : result.partialValue
            }
            let bitrate = bits ?? nativeBits ?? fallbackBitrate ?? 0
            self = .transcode(container: container.lowercased(), bitrate: bitrate)
        }
    }

    /// The variant's part of a file name: "original" or "mp3-320000".
    var tag: String {
        switch self {
        case .original: "original"
        case .transcode(let container, let bitrate): "\(SongCacheKey.safeName(container))-\(bitrate)"
        }
    }

    init?(tag: String) {
        if tag == "original" {
            self = .original
            return
        }
        guard let dash = tag.lastIndex(of: "-"), let bitrate = Int(tag[tag.index(after: dash)...]),
            dash > tag.startIndex
        else { return nil }
        self = .transcode(container: String(tag[..<dash]), bitrate: bitrate)
    }
}

/// One cached song: an account's item in one variant.
public struct SongCacheKey: Hashable, Sendable {
    public let accountId: UUID
    public let itemId: String
    public let variant: SongCacheVariant

    public init(accountId: UUID, itemId: String, variant: SongCacheVariant) {
        self.accountId = accountId
        self.itemId = itemId
        self.variant = variant
    }

    private static let separator: Character = "~"
    private static let unencoded = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

    /// The file inside `directory`: one folder per account, then "<item>~<variant>.<container>".
    func file(in directory: URL, container: String?) -> URL {
        let item = itemId.addingPercentEncoding(withAllowedCharacters: Self.unencoded) ?? itemId
        let fileExtension = container.map(Self.safeName).flatMap { $0.isEmpty ? nil : $0 } ?? "audio"
        return directory.appending(path: accountId.uuidString, directoryHint: .isDirectory)
            .appending(path: "\(item)\(Self.separator)\(variant.tag).\(fileExtension)")
    }

    /// Reads a key back from a cached file's name and its account folder.
    init?(file: URL) {
        guard let accountId = UUID(uuidString: file.deletingLastPathComponent().lastPathComponent) else { return nil }
        let name = file.deletingPathExtension().lastPathComponent
        guard let separator = name.lastIndex(of: Self.separator),
            let itemId = String(name[..<separator]).removingPercentEncoding, !itemId.isEmpty,
            let variant = SongCacheVariant(tag: String(name[name.index(after: separator)...]))
        else { return nil }
        self.init(accountId: accountId, itemId: itemId, variant: variant)
    }

    /// The container a cached file plays as, from its extension.
    static func container(of file: URL) -> String? {
        let value = file.pathExtension.lowercased()
        return value.isEmpty || value == "audio" ? nil : value
    }

    static func safeName(_ value: String) -> String {
        String(value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII })
    }
}
