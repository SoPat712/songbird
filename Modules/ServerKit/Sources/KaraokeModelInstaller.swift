import AppleArchive
import CoreML
import CryptoKit
import Foundation
import System

/// Verifies model archives and commits compiled models without replacing a working installation early.
public struct KaraokeModelInstaller: KaraokeModelInstalling {
    private static let packageName = "HTDemucsCore.mlpackage"
    private static let compiledName = "HTDemucsCore.mlmodelc"
    private static let metadataName = "installed.json"
    private let extract: @Sendable (URL, URL) throws -> Void
    private let compile: @Sendable (URL) async throws -> URL

    /// Creates an installer backed by AppleArchive and Core ML.
    public init() {
        extract = Self.extractArchive
        compile = { try await MLModel.compileModel(at: $0) }
    }

    init(
        extract: @escaping @Sendable (URL, URL) throws -> Void,
        compile: @escaping @Sendable (URL) async throws -> URL
    ) {
        self.extract = extract
        self.compile = compile
    }

    /// Checks the exact byte count and SHA-256 using bounded reads on a background task.
    public func verify(archive: URL, manifest: KaraokeModelManifest) async throws {
        let task = Task.detached(priority: .utility) {
            try Self.verifyArchive(archive, manifest: manifest)
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Compiles and commits an archive, removing its temporary files even when installation fails.
    public func install(
        archive: URL, manifest: KaraokeModelManifest, directory: URL
    ) async throws -> InstalledKaraokeModel {
        let task = Task.detached(priority: .utility) {
            try await self.installArchive(
                archive, manifest: manifest, directory: directory.standardizedFileURL.resolvingSymlinksInPath()
            )
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Restores metadata only when it names the expected compiled directory inside the model store.
    public static func installed(in directory: URL) throws -> InstalledKaraokeModel? {
        let directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        let metadata = directory.appendingPathComponent(metadataName)
        guard FileManager.default.fileExists(atPath: metadata.path(percentEncoded: false)) else { return nil }
        let record = try JSONDecoder().decode(InstalledKaraokeModel.self, from: Data(contentsOf: metadata))
        try record.manifest.validate()
        let expected = compiledURL(in: directory, version: record.manifest.version)
        let expectedPath = expected.path(percentEncoded: false)
        guard record.compiledURL.isFileURL,
            record.compiledURL.standardizedFileURL.path(percentEncoded: false) == expectedPath
        else {
            throw Failure.invalidInstalledRecord
        }
        // Checked before resolving links: resolving a path that doesn't exist can drop /private and fail the match.
        guard FileManager.default.fileExists(atPath: expectedPath) else { return nil }
        guard expected.resolvingSymlinksInPath().path(percentEncoded: false) == expectedPath else {
            throw Failure.invalidInstalledRecord
        }
        let values = try expected.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { return nil }
        return record
    }

    /// Hashes a file with one-megabyte reads. Use a background executor for large files.
    public static func streamingSHA256(of file: URL) throws -> String {
        try digest(of: file).sha256
    }

    private func installArchive(
        _ archive: URL, manifest: KaraokeModelManifest, directory: URL
    ) async throws -> InstalledKaraokeModel {
        let files = FileManager.default
        defer { try? files.removeItem(at: archive) }
        try Self.verifyArchive(archive, manifest: manifest)
        let previous = try Self.installed(in: directory)
        if let previous, previous.manifest.version == manifest.version {
            guard previous.manifest.sha256.lowercased() == manifest.sha256.lowercased(),
                previous.manifest.sizeBytes == manifest.sizeBytes
            else {
                throw Failure.versionAlreadyInstalled
            }
            Self.removeOrphanVersions(in: directory, keeping: previous.manifest)
            return previous
        }

        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        let source = staging.appendingPathComponent("source", isDirectory: true)
        let ready = staging.appendingPathComponent("compiled", isDirectory: true)
        defer { try? files.removeItem(at: staging) }
        try files.createDirectory(at: source, withIntermediateDirectories: true)
        try extract(archive, source)
        try Task.checkCancellation()
        let package = source.appendingPathComponent(Self.packageName, isDirectory: true)
        let packageValues = try package.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard packageValues.isDirectory == true, packageValues.isSymbolicLink != true else {
            throw Failure.invalidArchive
        }
        let compiled = try await compile(package)
        defer { try? files.removeItem(at: compiled) }
        try Task.checkCancellation()
        let compiledValues = try compiled.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard compiledValues.isDirectory == true, compiledValues.isSymbolicLink != true else {
            throw Failure.invalidCompiledModel
        }
        try files.createDirectory(at: ready, withIntermediateDirectories: true)
        try files.moveItem(at: compiled, to: ready.appendingPathComponent(Self.compiledName, isDirectory: true))
        try files.removeItem(at: source)

        let destination = directory.appendingPathComponent(manifest.version, isDirectory: true)
        let record = InstalledKaraokeModel(
            manifest: manifest, compiledURL: Self.compiledURL(in: directory, version: manifest.version)
        )
        let metadata = try JSONEncoder().encode(record)
        try Task.checkCancellation()
        if files.fileExists(atPath: destination.path(percentEncoded: false)) {
            // This version is not the current installation; a prior interrupted attempt may have left it.
            try files.removeItem(at: destination)
        }
        try files.moveItem(at: ready, to: destination)
        var committed = false
        defer {
            if !committed { try? files.removeItem(at: destination) }
        }
        try metadata.write(to: directory.appendingPathComponent(Self.metadataName), options: .atomic)
        committed = true
        Self.removeOrphanVersions(in: directory, keeping: manifest)
        return record
    }

    private static func removeOrphanVersions(in directory: URL, keeping manifest: KaraokeModelManifest) {
        let files = FileManager.default
        guard
            let entries = try? files.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: .skipsHiddenFiles
            )
        else { return }
        for entry in entries {
            let version = entry.lastPathComponent
            guard version != manifest.version, version.caseInsensitiveCompare("Transfer") != .orderedSame,
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                values.isDirectory == true, values.isSymbolicLink != true
            else { continue }
            let candidate = KaraokeModelManifest(
                version: version, sha256: manifest.sha256, sizeBytes: manifest.sizeBytes,
                computeUnits: manifest.computeUnits, url: manifest.url, license: manifest.license
            )
            do { try candidate.validate() } catch { continue }
            // The compiled child distinguishes version folders from unrelated store metadata.
            let compiled = entry.appendingPathComponent(compiledName, isDirectory: true)
            guard let compiledValues = try? compiled.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                compiledValues.isDirectory == true, compiledValues.isSymbolicLink != true
            else { continue }
            try? files.removeItem(at: entry)
        }
    }

    private static func compiledURL(in directory: URL, version: String) -> URL {
        directory.appendingPathComponent(version, isDirectory: true)
            .appendingPathComponent(compiledName, isDirectory: true)
    }

    private static func verifyArchive(_ archive: URL, manifest: KaraokeModelManifest) throws {
        try manifest.validate()
        let actual = try digest(of: archive)
        guard actual.size == manifest.sizeBytes else { throw Failure.archiveSizeMismatch }
        guard actual.sha256 == manifest.sha256.lowercased() else { throw Failure.archiveHashMismatch }
    }

    private static func digest(of file: URL) throws -> (sha256: String, size: Int64) {
        guard file.isFileURL else { throw URLError(.badURL) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var size: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount: 1_024 * 1_024), !data.isEmpty else { break }
            hash.update(data: data)
            size += Int64(data.count)
        }
        return (hash.finalize().map { String(format: "%02x", $0) }.joined(), size)
    }

    private static func extractArchive(_ archive: URL, to directory: URL) throws {
        guard
            let file = ArchiveByteStream.fileStream(
                path: FilePath(archive.path(percentEncoded: false)), mode: .readOnly, options: [], permissions: []
            )
        else { throw Failure.invalidArchive }
        defer { try? file.close() }
        guard let decompressed = ArchiveByteStream.decompressionStream(readingFrom: file) else {
            throw Failure.invalidArchive
        }
        defer { try? decompressed.close() }
        guard let decoded = ArchiveStream.decodeStream(readingFrom: decompressed) else {
            throw Failure.invalidArchive
        }
        defer { try? decoded.close() }
        guard
            let extracted = ArchiveStream.extractStream(
                extractingTo: FilePath(directory.path(percentEncoded: false)),
                selectUsing: { message, path, data in
                    if message == .extractFail { return .cancel }
                    guard message == .extractBegin else { return .ok }
                    let components = path.description.split(separator: "/", omittingEmptySubsequences: false)
                    guard components.first == Substring(packageName),
                        components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                        case .header(let header)? = data,
                        header.entryType == .regularFile || header.entryType == .directory
                    else { return .cancel }
                    return .ok
                }
            )
        else { throw Failure.invalidArchive }
        var closed = false
        defer { if !closed { try? extracted.close() } }
        _ = try ArchiveStream.process(readingFrom: decoded, writingTo: extracted)
        // Extraction may defer directory attributes and contents until close.
        closed = true
        try extracted.close()
    }

    private enum Failure: LocalizedError {
        case archiveSizeMismatch
        case archiveHashMismatch
        case invalidArchive
        case invalidCompiledModel
        case invalidInstalledRecord
        case versionAlreadyInstalled

        var errorDescription: String? {
            switch self {
            case .archiveSizeMismatch:
                String(localized: "The model download was incomplete. Retry the download.")
            case .archiveHashMismatch:
                String(localized: "The model checksum did not match. Retry the download.")
            case .invalidArchive:
                String(localized: "The model archive could not be opened. Retry the download.")
            case .invalidCompiledModel:
                String(localized: "The downloaded model is invalid. Try downloading it again.")
            case .invalidInstalledRecord:
                String(localized: "The saved model information is invalid. Delete the model and download it again.")
            case .versionAlreadyInstalled:
                String(
                    localized:
                        "The server changed this model without changing its version. Ask the server administrator to publish a new version."
                )
            }
        }
    }
}
