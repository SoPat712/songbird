import Foundation
import Observation
import SongbirdModels

/// Bytes received for a karaoke archive; totals come from its verified manifest.
public struct KaraokeModelProgress: Equatable, Sendable {
    /// Archive bytes received so far.
    public let bytes: Int64
    /// Expected archive bytes from the manifest.
    public let total: Int64

    /// Creates progress with bounded, nonnegative byte counts.
    public init(bytes: Int64, total: Int64) {
        self.total = max(1, total)
        self.bytes = min(max(0, bytes), self.total)
    }

    /// The completed portion of the archive.
    public var fraction: Double { Double(bytes) / Double(total) }
}

/// An explicit download's progress, including local verification and compilation.
public enum KaraokeModelDownloadState: Equatable, Sendable {
    case notDownloaded
    case downloading(KaraokeModelProgress)
    case verifying
    case installing
    case ready(version: String)
    case failed(message: String)
    case updateAvailable(version: String)
}

/// An account server's opt-in karaoke download. Installing never changes a running audio graph.
@MainActor
@Observable
public final class KaraokeModelStore {
    /// The current transfer or installed-model state.
    public private(set) var state: KaraokeModelDownloadState = .notDownloaded
    /// Metadata only; fetching it never starts the archive transfer.
    public private(set) var manifest: KaraokeModelManifest?
    /// The compiled model committed for this account server.
    public private(set) var installed: InstalledKaraokeModel?
    /// Whether future transfer requests may use cellular data.
    public private(set) var allowsCellular = false
    /// Whether a transfer was stopped and can be explicitly resumed.
    public private(set) var isPaused = false
    /// Whether the initial disk snapshot has been read.
    public private(set) var isLoaded = false
    /// Whether a transfer action is waiting for its persistent state.
    public private(set) var isChangingDownload = false
    /// Whether this connection advertises a verified model.
    public private(set) var supportsDownload = false
    /// A newly installed model is picked up before the first song of the next launch.
    public private(set) var turnsOnNextLaunch = false

    @ObservationIgnored private var service: AllstarrService?
    @ObservationIgnored private let downloader: any KaraokeModelDownloading
    @ObservationIgnored private let installer: any KaraokeModelInstalling
    @ObservationIgnored private let files: KaraokeModelFiles
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var pending: KaraokeModelPending?
    @ObservationIgnored private var operationID: UUID?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var processing: Task<Void, Never>?
    @ObservationIgnored private var connected = false
    @ObservationIgnored private var hasRestoredTask = false
    @ObservationIgnored private var finishedBackgroundEvents = false
    @ObservationIgnored private var backgroundCompletion: (@MainActor @Sendable () -> Void)?

    init(
        directory: URL, downloader: any KaraokeModelDownloading,
        installer: any KaraokeModelInstalling = KaraokeModelInstaller(),
        libraryDirectory: URL? = nil
    ) {
        self.directory = directory
        self.downloader = downloader
        self.installer = installer
        files = KaraokeModelFiles(directory: directory, libraryDirectory: libraryDirectory)
    }

    /// The Settings section remains available for managing an installed model while offline.
    public var isVisible: Bool { Self.showsSection(supportsDownload: supportsDownload, isInstalled: installed != nil) }

    /// The visibility rule shared by Settings and its fixtures.
    public nonisolated static func showsSection(supportsDownload: Bool, isInstalled: Bool) -> Bool {
        supportsDownload || isInstalled
    }

    /// Restores local state and reads only metadata from a server advertising the feature.
    public func refresh(service: AllstarrService?, session: URLSession = .api) async {
        self.service = service
        supportsDownload =
            service?.connection.isAllstarr == true && service?.capabilities?.supports(.karaokeModel) == true
        await restore()
        guard supportsDownload, let service else {
            manifest = nil
            settle()
            return
        }
        do {
            let value = try await service.karaokeModel(session: session)
            guard self.service === service else { return }
            manifest = value
            supportsDownload = value != nil
            settle()
        } catch {
            guard self.service === service, operationID == nil else { return }
            if installed == nil { state = .failed(message: error.localizedDescription) }
        }
    }

    /// Starts or resumes only in response to the listener's Download, Resume, Update or Retry action.
    public func download() async {
        await restore()
        guard !isChangingDownload, operationID == nil || isPaused, supportsDownload, let service, let manifest else {
            return
        }
        isChangingDownload = true
        defer { isChangingDownload = false }
        do {
            let request = try service.karaokeModelRequest(for: manifest, allowsCellular: allowsCellular)
            let resumeData: Data?
            if pending?.manifest == manifest {
                resumeData = try await files.resumeData()
            } else {
                try await files.clearTransfer()
                resumeData = nil
            }
            let id = UUID()
            let value = KaraokeModelPending(id: id, manifest: manifest, url: try modelURL(request), isDownloading: true)
            pending = value
            operationID = id
            isPaused = false
            finishedBackgroundEvents = false
            try await files.save(value)
            await connect(value)
            state = .downloading(KaraokeModelProgress(bytes: 0, total: manifest.sizeBytes))
            await downloader.start(request, id: id, resumeData: resumeData)
        } catch {
            operationID = nil
            state = .failed(message: error.localizedDescription)
        }
    }

    /// Pauses the transfer and saves URLSession's opaque resume data across launches.
    public func pause() async {
        await restore()
        await stopDownload()
    }

    /// Cancels the active transfer while retaining its partial data for an explicit later resume.
    public func cancel() async {
        await restore()
        await stopDownload()
    }

    /// Restores installed state without contacting a server.
    public func restoreLocalState() async { await restore() }

    /// Saves the bandwidth preference. A running transfer pauses before changing its network policy.
    public func setAllowsCellular(_ value: Bool) async {
        await restore()
        guard !isChangingDownload, allowsCellular != value else { return }
        if case .downloading = state { await stopDownload() }
        allowsCellular = value
        do { try await files.saveAllowsCellular(value) } catch { state = .failed(message: error.localizedDescription) }
    }

    /// Removes the installed model and every partial file for this account server.
    public func delete() async {
        await restore()
        guard !isChangingDownload else { return }
        isChangingDownload = true
        defer { isChangingDownload = false }
        operationID = nil
        _ = await downloader.pause()
        processing?.cancel()
        await processing?.value
        do {
            try await files.delete()
            installed = nil
            pending = nil
            allowsCellular = false
            isPaused = false
            turnsOnNextLaunch = false
            state = .notDownloaded
        } catch {
            state = .failed(message: error.localizedDescription)
        }
    }

    func restore() async {
        if let loading {
            await loading.value
            return
        }
        guard !isLoaded else { return }
        let task = Task {
            defer {
                isLoaded = true
                loading = nil
            }
            do {
                let snapshot = try await files.load()
                installed = snapshot.installed
                if let installed { try await files.activate(installed) }
                allowsCellular = snapshot.allowsCellular
                pending = snapshot.pending
                settle()
                guard let pending else { return }
                isPaused = !pending.isDownloading
                if pending.isDownloading || snapshot.archive != nil { operationID = pending.id }
                await connect(pending)
                if let archive = snapshot.archive, self.pending?.id == pending.id, operationID == pending.id {
                    await receive(.completed(pending.id, archive))
                } else if operationID == pending.id, pending.isDownloading,
                    state != .verifying, state != .installing, !hasRestoredTask
                {
                    // A terminated or failed transfer needs a listener's Resume tap to use the network again.
                    var paused = pending
                    paused.isDownloading = false
                    self.pending = paused
                    isPaused = true
                    state = .notDownloaded
                    try await files.save(paused)
                }
            } catch { state = .failed(message: error.localizedDescription) }
        }
        loading = task
        await task.value
    }

    func handleBackgroundEvents(completion: @escaping @MainActor @Sendable () -> Void) async {
        backgroundCompletion = completion
        await restore()
        if !connected || finishedBackgroundEvents { completeBackgroundEvents() }
    }

    private func connect(_ pending: KaraokeModelPending) async {
        connected = true
        let restored = await downloader.connect(expectedURL: pending.url) { [weak self] event in
            await self?.receive(event)
        }
        hasRestoredTask = restored == pending.id
        if restored == pending.id, pending.isDownloading, self.pending?.id == pending.id, operationID == pending.id {
            operationID = restored
            if state != .verifying, state != .installing {
                state = .downloading(KaraokeModelProgress(bytes: 0, total: pending.manifest.sizeBytes))
            }
        }
    }

    private func stopDownload() async {
        guard !isChangingDownload, case .downloading = state else { return }
        isChangingDownload = true
        defer { isChangingDownload = false }
        operationID = nil
        let resumeData = await downloader.pause()
        do {
            try await files.saveResumeData(resumeData, preservingExisting: true)
            if var pending {
                pending.isDownloading = false
                self.pending = pending
                try await files.save(pending)
            }
            isPaused = true
            state = .notDownloaded
        } catch { state = .failed(message: error.localizedDescription) }
    }

    private func receive(_ event: KaraokeModelDownloadEvent) async {
        switch event {
        case .progress(let id, let bytes, _):
            guard operationID == id, let pending else { return }
            state = .downloading(KaraokeModelProgress(bytes: bytes, total: pending.manifest.sizeBytes))
        case .completed(let id, let archive):
            guard operationID == id, let pending else {
                await files.removeArchive(archive)
                return
            }
            guard processing == nil else { return }
            let task = Task {
                do {
                    state = .verifying
                    try await installer.verify(archive: archive, manifest: pending.manifest)
                    try Task.checkCancellation()
                    guard operationID == id else { return }
                    state = .installing
                    let model = try await installer.install(
                        archive: archive, manifest: pending.manifest, directory: directory)
                    guard operationID == id else { return }
                    installed = model
                    turnsOnNextLaunch = true
                    try await files.activate(model)
                    try await files.clearTransfer()
                    self.pending = nil
                    operationID = nil
                    isPaused = false
                    settle()
                } catch {
                    guard operationID == id else { return }
                    operationID = nil
                    await files.removeArchive(archive)
                    try? await files.saveResumeData(nil)
                    if var pending = self.pending {
                        pending.isDownloading = false
                        self.pending = pending
                        try? await files.save(pending)
                    }
                    state = .failed(message: error.localizedDescription)
                }
            }
            processing = task
            await task.value
            processing = nil
        case .failed(let id, let message, let resumeData):
            guard operationID == id else { return }
            operationID = nil
            do {
                try await files.saveResumeData(resumeData, preservingExisting: true)
                if var pending {
                    pending.isDownloading = false
                    self.pending = pending
                    try await files.save(pending)
                }
                isPaused = true
                state = .failed(message: message)
            } catch { state = .failed(message: error.localizedDescription) }
        case .finishedBackgroundEvents:
            finishedBackgroundEvents = true
            completeBackgroundEvents()
        }
    }

    private func completeBackgroundEvents() {
        let completion = backgroundCompletion
        backgroundCompletion = nil
        completion?()
    }

    private func settle() {
        guard operationID == nil || isPaused else { return }
        if let installed {
            if let manifest, manifest.version != installed.manifest.version {
                state = .updateAvailable(version: manifest.version)
            } else {
                state = .ready(version: installed.manifest.version)
            }
        } else {
            state = .notDownloaded
        }
    }

    private func modelURL(_ request: URLRequest) throws -> URL {
        guard let url = request.url else { throw URLError(.badURL) }
        return url
    }
}

private struct KaraokeModelPending: Codable, Sendable {
    let id: UUID
    let manifest: KaraokeModelManifest
    let url: URL
    var isDownloading: Bool
}

private actor KaraokeModelFiles {
    struct Snapshot: Sendable {
        let installed: InstalledKaraokeModel?
        let pending: KaraokeModelPending?
        let archive: URL?
        let allowsCellular: Bool
    }

    private let directory: URL
    private let libraryDirectory: URL?
    private var transferDirectory: URL { directory.appending(path: "Transfer", directoryHint: .isDirectory) }

    init(directory: URL, libraryDirectory: URL?) {
        self.directory = directory
        self.libraryDirectory = libraryDirectory
    }

    func load() throws -> Snapshot {
        // A process exit during extraction can leave its private staging directory behind.
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
        for entry in entries where entry.lastPathComponent.hasPrefix(".install-") {
            guard UUID(uuidString: String(entry.lastPathComponent.dropFirst(9))) != nil,
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                values.isDirectory == true, values.isSymbolicLink != true
            else { continue }
            try FileManager.default.removeItem(at: entry)
        }
        let installed = try KaraokeModelInstaller.installed(in: directory)
        let pending = try read(KaraokeModelPending.self, at: transferDirectory.appending(path: "pending.json"))
        let archive = pending.map { transferDirectory.appending(path: "\($0.id.uuidString).aar") }
            .flatMap { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) ? $0 : nil }
        let allowsCellular = try read(Bool.self, at: directory.appending(path: "cellular.json")) ?? false
        return Snapshot(installed: installed, pending: pending, archive: archive, allowsCellular: allowsCellular)
    }

    func save(_ pending: KaraokeModelPending) throws {
        try write(pending, to: transferDirectory.appending(path: "pending.json"))
    }

    func resumeData() throws -> Data? {
        let url = transferDirectory.appending(path: "resume.data")
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        return try Data(contentsOf: url)
    }

    func saveResumeData(_ data: Data?, preservingExisting: Bool = false) throws {
        let url = transferDirectory.appending(path: "resume.data")
        if let data {
            try FileManager.default.createDirectory(at: transferDirectory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } else if !preservingExisting, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func saveAllowsCellular(_ value: Bool) throws { try write(value, to: directory.appending(path: "cellular.json")) }

    func activate(_ model: InstalledKaraokeModel) throws {
        var scopedDirectory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try scopedDirectory.setResourceValues(values)
        guard let libraryDirectory else { return }
        try write(model, to: libraryDirectory.appending(path: "active.json"))
    }

    func clearTransfer() throws {
        if FileManager.default.fileExists(atPath: transferDirectory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: transferDirectory)
        }
    }

    func removeArchive(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    func delete() throws {
        if let libraryDirectory {
            let activeURL = libraryDirectory.appending(path: "active.json")
            if let active = try read(InstalledKaraokeModel.self, at: activeURL),
                active.compiledURL.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
                    .resolvingSymlinksInPath()
                    == directory.standardizedFileURL.resolvingSymlinksInPath()
            {
                try FileManager.default.removeItem(at: activeURL)
            }
        }
        if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: directory)
        }
        try saveAllowsCellular(false)
    }

    private func read<Value: Decodable>(_ type: Value.Type, at url: URL) throws -> Value? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    private func write<Value: Encodable>(_ value: Value, to url: URL) throws {
        var parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try parent.setResourceValues(values)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
