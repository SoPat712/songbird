import Foundation

/// A verified karaoke model advertised by the account's server.
public struct KaraokeModelManifest: Codable, Equatable, Sendable {
    /// The server's immutable model revision.
    public let version: String
    /// The archive's hexadecimal SHA-256 digest.
    public let sha256: String
    /// The complete archive's byte count.
    public let sizeBytes: Int64
    /// The preferred execution hardware; `neuralEngine` selects CPU and Neural Engine.
    public let computeUnits: String
    /// The authenticated file route relative to the server.
    public let url: String
    /// The model's license identifier.
    public let license: String

    /// Creates the metadata used to verify and install a model archive.
    public init(version: String, sha256: String, sizeBytes: Int64, computeUnits: String, url: String, license: String) {
        self.version = version
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.computeUnits = computeUnits
        self.url = url
        self.license = license
    }

    /// Rejects unsafe directory names and incomplete integrity metadata before downloading.
    public func validate() throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let reserved = ["transfer", "installed.json", "cellular.json", "active.json", "accounts"]
        guard !version.isEmpty, version != ".", version != "..", !version.hasPrefix("."),
            !reserved.contains(version.lowercased()),
            version.unicodeScalars.allSatisfy(allowed.contains), sizeBytes > 0,
            sha256.count == 64, sha256.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else {
            throw URLError(.cannotParseResponse)
        }
    }
}

/// The installed archive metadata and its compiled model on this device.
public struct InstalledKaraokeModel: Codable, Equatable, Sendable {
    /// The metadata verified before installation.
    public let manifest: KaraokeModelManifest
    /// The committed Core ML compiled directory.
    public let compiledURL: URL

    /// Records a compiled model after a successful installation.
    public init(manifest: KaraokeModelManifest, compiledURL: URL) {
        self.manifest = manifest
        self.compiledURL = compiledURL
    }
}

/// Installation work that runs away from the main actor.
public protocol KaraokeModelInstalling: Sendable {
    /// Checks the archive incrementally before any extraction or compilation.
    func verify(archive: URL, manifest: KaraokeModelManifest) async throws
    /// Installs a compiled model and replaces the previous version only after success.
    func install(archive: URL, manifest: KaraokeModelManifest, directory: URL) async throws -> InstalledKaraokeModel
}
