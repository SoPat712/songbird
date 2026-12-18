import CoreML
import Foundation
import Player
import ServerKit

enum KaraokeModelSetup {
    struct Configuration: Sendable {
        let modelAvailable: Bool
        let preparationFailed: Bool
        let compiledURL: URL?
        /// The vocals-only model run beside the main one, when the phone has it.
        var vocalsURL: URL? = nil
        /// Four sources, or six when the main model also separates guitar and piano (htdemucs_6s).
        var sourceCount = 4

        static let unavailable = Configuration(
            modelAvailable: false, preparationFailed: false, compiledURL: nil
        )

        @MainActor
        func configure(player: PlayerController) {
            guard let compiledURL else { return }
            // Always the GPU for now. On an iPhone 17 Pro, Core ML planned all 2,129 operations of the Neural Engine
            // model on the CPU (its 343,980-sample waveform branch is too long for the Neural Engine), and asking for
            // the Neural Engine took 3.1 s per 5.85 s segment against 0.22 s on the GPU.
            player.setKaraokeModel(at: compiledURL, vocalsAt: vocalsURL, computeUnits: .cpuAndGPU)
        }
    }

    static func prepare() async -> Configuration {
        #if DEBUG
        let debug = await Task.detached(priority: .utility) { prepareDebugModel() }.value
        if debug.modelAvailable { return debug }
        #endif
        guard let installed = await KaraokeModelStores.installedModelForLaunch() else { return .unavailable }
        return Configuration(
            modelAvailable: true, preparationFailed: false, compiledURL: installed.compiledURL
        )
    }

    /// A model copied into Documents by hand. A test build plays it ahead of the server's download, so Settings
    /// says so.
    struct HandLoaded: Sendable, Equatable {
        let bytes: Int64
    }

    /// The hand-loaded model this launch would use, with its size on disk; nil in a release build.
    static func handLoadedModel() async -> HandLoaded? {
        #if DEBUG
        await Task.detached(priority: .utility) { handLoaded() }.value
        #else
        nil
        #endif
    }

    #if DEBUG
    private static func handLoaded() -> HandLoaded? {
        let files = FileManager.default
        guard
            let documents = try? files.url(
                for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false
            )
        else { return nil }
        let source = debugSource(in: documents).url
        guard files.fileExists(atPath: source.path(percentEncoded: false)) else { return nil }
        let vocals = documents.appending(path: "StemsVocals/HTDemucsCore.mlpackage", directoryHint: .isDirectory)
        var bytes: Int64 = 0
        for package in [source, vocals] {
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
            guard let enumerator = files.enumerator(at: package, includingPropertiesForKeys: keys) else { continue }
            for case let file as URL in enumerator {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else {
                    continue
                }
                bytes += Int64(values.fileSize ?? 0)
            }
        }
        return HandLoaded(bytes: bytes)
    }

    /// The Documents package a test build reads its model from, and whether it is the six-source one.
    private static func debugSource(in documents: URL) -> (url: URL, usesSixSources: Bool) {
        let files = FileManager.default
        // The four-source Neural Engine rewrite (StemsANE) is used; the six-source model (Stems6: guitar and piano too)
        // only with `-SongbirdDebugSixStems`. Six stems were too weak: even with every stem off, much of the
        // audio came through; htdemucs_6s separates vocals worse than htdemucs. Both run on the GPU.
        let sixSources = documents.appending(path: "Stems6/HTDemucsCore.mlpackage", directoryHint: .isDirectory)
        let neuralEngine = documents.appending(path: "StemsANE/HTDemucsCore.mlpackage", directoryHint: .isDirectory)
        let chooses = !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStemsFolder")
        let usesSixSources =
            chooses && ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSixStems")
            && files.fileExists(atPath: sixSources.path(percentEncoded: false))
        let url =
            usesSixSources
            ? sixSources
            : chooses && files.fileExists(atPath: neuralEngine.path(percentEncoded: false))
                ? neuralEngine
                : DebugStemsModel.sourceURL(in: documents)
        return (url, usesSixSources)
    }

    private static func prepareDebugModel() -> Configuration {
        let files = FileManager.default
        guard
            let documents = try? files.url(
                for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false
            )
        else { return .unavailable }
        let (sourceURL, usesSixSources) = debugSource(in: documents)
        guard files.fileExists(atPath: sourceURL.path(percentEncoded: false)) else { return .unavailable }
        // `Documents/StemsVocals` holds htdemucs_ft's vocals specialist; karaoke takes its vocals.
        let vocals = documents.appending(path: "StemsVocals/HTDemucsCore.mlpackage", directoryHint: .isDirectory)
        let vocalsURL =
            files.fileExists(atPath: vocals.path(percentEncoded: false)) ? try? compiledURL(from: vocals) : nil
        do {
            let compiled = try compiledURL(from: sourceURL)
            removeUnusedCompiledModels(keeping: [compiled, vocalsURL].compactMap { $0 })
            return Configuration(
                modelAvailable: true, preparationFailed: false, compiledURL: compiled, vocalsURL: vocalsURL,
                sourceCount: usesSixSources ? 6 : 4
            )
        } catch {
            return Configuration(
                modelAvailable: true, preparationFailed: true, compiledURL: nil
            )
        }
    }

    /// Compiled copies of models no longer in Documents, or from earlier installs, are about 100 MB each.
    private static func removeUnusedCompiledModels(keeping used: [URL]) {
        let files = FileManager.default
        guard
            let support = try? files.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
            )
        else { return }
        let root = support.appending(path: "KaraokeModels", directoryHint: .isDirectory)
        let keep = Set(used.map { $0.deletingLastPathComponent().standardizedFileURL.lastPathComponent })
        for folder in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where !keep.contains(folder.lastPathComponent) {
            try? files.removeItem(at: folder)
        }
    }

    private static func compiledURL(from sourceURL: URL) throws -> URL {
        let files = FileManager.default
        let support = try files.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        // Named after the model's Documents folder ("StemsANE", "StemsVocals"): the full path changes with every
        // install, so a key from it compiled the model again each time and left the old copy behind.
        let directory = support.appending(
            path: "KaraokeModels/\(sourceURL.deletingLastPathComponent().lastPathComponent)",
            directoryHint: .isDirectory
        )
        let specification = sourceURL.appending(path: "Data/com.apple.CoreML/model.mlmodel")
        let modified =
            try files.attributesOfItem(atPath: specification.path(percentEncoded: false))[.modificationDate]
            as? Date ?? .distantPast
        let destination = directory.appending(
            path: "HTDemucsCore-\(modified.timeIntervalSince1970).mlmodelc", directoryHint: .isDirectory
        )
        if files.fileExists(atPath: destination.path(percentEncoded: false)) { return destination }

        try Task.checkCancellation()
        let compiled = try MLModel.compileModel(at: sourceURL)
        defer { try? files.removeItem(at: compiled) }
        try? files.removeItem(at: directory)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try files.moveItem(at: compiled, to: destination)
        return destination
    }
    #endif
}
