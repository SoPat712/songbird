import Foundation
import Testing

@testable import ServerKit

struct KaraokeModelInstallerTests {
    private static let abcHash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    @Test func streamingHashUsesDecodedFilePaths() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try Self.archive(in: root)

        #expect(try KaraokeModelInstaller.streamingSHA256(of: archive) == Self.abcHash)
    }

    @Test func verifiesMatchingSizeAndCaseInsensitiveHash() async throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try Self.archive(in: root)

        try await KaraokeModelInstaller().verify(
            archive: archive, manifest: Self.manifest(hash: Self.abcHash.uppercased())
        )
        #expect(FileManager.default.fileExists(atPath: archive.path(percentEncoded: false)))
    }

    @Test func rejectsMismatchingHash() async throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try Self.archive(in: root)

        await #expect(throws: (any Error).self) {
            try await KaraokeModelInstaller().verify(
                archive: archive, manifest: Self.manifest(hash: String(repeating: "0", count: 64))
            )
        }
    }

    @Test func rejectsMismatchingSize() async throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try Self.archive(in: root)

        await #expect(throws: (any Error).self) {
            try await KaraokeModelInstaller().verify(archive: archive, manifest: Self.manifest(size: 4))
        }
    }

    @Test func commitsCompiledModelAndThenRemovesPreviousVersion() async throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("model store", isDirectory: true)
        let first = try await Self.installer().install(
            archive: Self.archive(in: root), manifest: Self.manifest(version: "v1"), directory: store
        )
        let replacement = KaraokeModelInstaller(extract: Self.extractFixture) { package in
            guard FileManager.default.fileExists(atPath: first.compiledURL.path(percentEncoded: false)),
                try KaraokeModelInstaller.installed(in: store) == first
            else {
                throw FixtureFailure.previousModelRemovedEarly
            }
            return try Self.compileFixture(package)
        }
        let archive = try Self.archive(in: root)
        let second = try await replacement.install(
            archive: archive, manifest: Self.manifest(version: "v2"), directory: store
        )

        #expect(try KaraokeModelInstaller.installed(in: store) == second)
        #expect(!FileManager.default.fileExists(atPath: first.compiledURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: archive.path(percentEncoded: false)))
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: store.path(percentEncoded: false)).sorted()
                == ["installed.json", "v2"])
        #expect(
            try FileManager.default.contentsOfDirectory(
                atPath: second.compiledURL.deletingLastPathComponent().path(percentEncoded: false)
            ) == ["HTDemucsCore.mlmodelc"])
    }

    @Test func failedCompilationKeepsPreviousModelAndCleansTemporaryFiles() async throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("model store", isDirectory: true)
        let first = try await Self.installer().install(
            archive: Self.archive(in: root), manifest: Self.manifest(version: "v1"), directory: store
        )
        let replacement = KaraokeModelInstaller(extract: Self.extractFixture) { _ in
            throw FixtureFailure.compilation
        }
        let archive = try Self.archive(in: root)

        await #expect(throws: FixtureFailure.compilation) {
            try await replacement.install(archive: archive, manifest: Self.manifest(version: "v2"), directory: store)
        }
        #expect(try KaraokeModelInstaller.installed(in: store) == first)
        #expect(FileManager.default.fileExists(atPath: first.compiledURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: archive.path(percentEncoded: false)))
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: store.path(percentEncoded: false)).sorted()
                == ["installed.json", "v1"])
    }

    @Test func removesOrphanVersionsOnlyAfterASuccessfulUpdate() async throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("model store", isDirectory: true)
        let current = try await Self.installer().install(
            archive: Self.archive(in: root), manifest: Self.manifest(version: "v2"), directory: store
        )
        let orphan = try Self.orphanVersion("v1", in: store)
        let transfer = try Self.orphanVersion("Transfer", in: store)
        let invalidVersion = try Self.orphanVersion("invalid version", in: store)
        let notes = store.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try Data("metadata".utf8).write(to: notes.appendingPathComponent("metadata.json"))
        let failing = KaraokeModelInstaller(extract: Self.extractFixture) { _ in
            throw FixtureFailure.compilation
        }

        await #expect(throws: FixtureFailure.compilation) {
            try await failing.install(
                archive: Self.archive(in: root), manifest: Self.manifest(version: "v3"), directory: store
            )
        }
        #expect(try KaraokeModelInstaller.installed(in: store) == current)
        #expect(FileManager.default.fileExists(atPath: current.compiledURL.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: orphan.path(percentEncoded: false)))

        let replacement = try await Self.installer().install(
            archive: Self.archive(in: root), manifest: Self.manifest(version: "v3"), directory: store
        )
        #expect(try KaraokeModelInstaller.installed(in: store) == replacement)
        #expect(!FileManager.default.fileExists(atPath: current.compiledURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: orphan.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: transfer.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: invalidVersion.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: notes.path(percentEncoded: false)))
    }

    @Test func successfulReuseAlsoRemovesOrphanVersions() async throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("model store", isDirectory: true)
        let current = try await Self.installer().install(
            archive: Self.archive(in: root), manifest: Self.manifest(version: "v2"), directory: store
        )
        let orphan = try Self.orphanVersion("v1", in: store)

        let reused = try await Self.installer().install(
            archive: Self.archive(in: root), manifest: Self.manifest(version: "v2"), directory: store
        )
        #expect(reused == current)
        #expect(FileManager.default.fileExists(atPath: current.compiledURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: orphan.path(percentEncoded: false)))
    }

    @Test func failedVerificationDeletesTheArchiveWithoutCreatingAnInstallation() async throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("model store", isDirectory: true)
        let archive = try Self.archive(in: root)

        await #expect(throws: (any Error).self) {
            try await Self.installer().install(archive: archive, manifest: Self.manifest(size: 4), directory: store)
        }
        #expect(!FileManager.default.fileExists(atPath: archive.path(percentEncoded: false)))
        #expect(try KaraokeModelInstaller.installed(in: store) == nil)
    }

    @Test func restoreRejectsMetadataPointingOutsideTheStore() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let record = InstalledKaraokeModel(
            manifest: Self.manifest(), compiledURL: root.appendingPathComponent("outside.mlmodelc", isDirectory: true)
        )
        try JSONEncoder().encode(record).write(to: root.appendingPathComponent("installed.json"))

        #expect(throws: (any Error).self) { try KaraokeModelInstaller.installed(in: root) }
    }

    @Test func restoreReturnsNilWhenTheCompiledDirectoryIsMissing() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let record = InstalledKaraokeModel(
            manifest: Self.manifest(),
            compiledURL: root.appendingPathComponent("v1/HTDemucsCore.mlmodelc", isDirectory: true)
        )
        try JSONEncoder().encode(record).write(to: root.appendingPathComponent("installed.json"))

        #expect(try KaraokeModelInstaller.installed(in: root) == nil)
    }

    private static func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Karaoke installer \(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func archive(in root: URL) throws -> URL {
        let archive = root.appendingPathComponent("model archive.aar")
        try Data("abc".utf8).write(to: archive)
        return archive
    }

    private static func manifest(
        version: String = "v1", hash: String = abcHash, size: Int64 = 3
    ) -> KaraokeModelManifest {
        KaraokeModelManifest(
            version: version, sha256: hash, sizeBytes: size, computeUnits: "all",
            url: "https://example.com/model.aar", license: "MIT"
        )
    }

    private static func installer() -> KaraokeModelInstaller {
        KaraokeModelInstaller(extract: extractFixture, compile: { try compileFixture($0) })
    }

    private static func orphanVersion(_ version: String, in store: URL) throws -> URL {
        let directory = store.appendingPathComponent(version, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("HTDemucsCore.mlmodelc", isDirectory: true),
            withIntermediateDirectories: true
        )
        return directory
    }

    private static func extractFixture(_ archive: URL, _ destination: URL) throws {
        let package = destination.appendingPathComponent("HTDemucsCore.mlpackage", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data("source".utf8).write(to: package.appendingPathComponent("Manifest.json"))
    }

    private static func compileFixture(_ package: URL) throws -> URL {
        let compiled = package.deletingLastPathComponent().appendingPathComponent(
            "compiled output.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: compiled, withIntermediateDirectories: true)
        try Data("compiled".utf8).write(to: compiled.appendingPathComponent("model.bin"))
        return compiled
    }

    private enum FixtureFailure: Error, Equatable {
        case compilation
        case previousModelRemovedEarly
    }
}
