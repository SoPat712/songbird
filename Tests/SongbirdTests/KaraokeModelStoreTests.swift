import Foundation
import Testing

@testable import ServerKit

@MainActor
struct KaraokeModelStoreTests {
    @Test func metadataDoesNotStartADownloadAndSuccessPassesThroughLocalWorkStates() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        #expect(fixture.store.state == .notDownloaded)
        let initialStarts = await fixture.downloader.starts
        #expect(initialStarts.isEmpty)
        var phases: [KaraokeModelDownloadState] = []
        await fixture.installer.observe { phases.append(fixture.store.state) }

        try await fixture.finishDownload()

        #expect(phases == [.verifying, .installing])
        #expect(fixture.store.state == .ready(version: "htdemucs-ane-1"))
        #expect(fixture.store.turnsOnNextLaunch)
        #expect(fixture.store.installed?.manifest.version == "htdemucs-ane-1")
        let starts = await fixture.downloader.starts
        #expect(starts.count == 1)
        #expect(!starts[0].request.allowsExpensiveNetworkAccess)
        #expect(!starts[0].request.allowsConstrainedNetworkAccess)
    }

    @Test func verificationFailureNeverInstalls() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        await fixture.installer.failVerification()
        try await fixture.finishDownload()
        guard case .failed = fixture.store.state else {
            Issue.record("Expected verification failure")
            return
        }
        #expect(fixture.store.installed == nil)
        let installs = await fixture.installer.installCount
        #expect(installs == 0)
    }

    @Test func pauseAndCancelBothRetainResumeData() async throws {
        for cancels in [false, true] {
            let fixture = try ModelStoreFixture()
            defer { fixture.removeFiles() }
            await fixture.load()
            await fixture.store.download()
            if cancels { await fixture.store.cancel() } else { await fixture.store.pause() }
            #expect(fixture.store.state == .notDownloaded)
            #expect(fixture.store.isPaused)
            await fixture.store.download()
            let starts = await fixture.downloader.starts
            #expect(starts.count == 2)
            #expect(starts[1].resumeData == Data("saved partial model".utf8))
        }
    }

    @Test func aNewStoreResumesPersistedPartialDataOnlyAfterATap() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        await fixture.store.download()
        await fixture.store.pause()
        let nextDownloader = ModelTestDownloader()
        let next = KaraokeModelStore(
            directory: fixture.directory, downloader: nextDownloader, installer: fixture.installer)
        await next.refresh(service: fixture.service, session: fixture.server.session)
        let beforeTap = await nextDownloader.starts
        #expect(beforeTap.isEmpty)
        #expect(next.isPaused)
        await next.download()
        let afterTap = await nextDownloader.starts
        #expect(afterTap.count == 1)
        #expect(afterTap.first?.resumeData == Data("saved partial model".utf8))
    }

    @Test func networkFailureSavesResumeDataForRetry() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        await fixture.store.download()
        let starts = await fixture.downloader.starts
        let first = try #require(starts.first)
        await fixture.downloader.emit(
            .failed(first.id, message: "Connection lost", resumeData: Data("network partial".utf8)))
        #expect(fixture.store.state == .failed(message: "Connection lost"))
        await fixture.store.download()
        let retried = await fixture.downloader.starts
        #expect(retried.last?.resumeData == Data("network partial".utf8))
    }

    @Test func stoppingWithoutNewResumeDataKeepsThePreviousPartialDownload() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        await fixture.store.download()
        await fixture.store.pause()
        await fixture.store.download()
        await fixture.downloader.setResumeData(nil)
        await fixture.store.cancel()
        await fixture.store.download()
        let starts = await fixture.downloader.starts
        #expect(starts.last?.resumeData == Data("saved partial model".utf8))
    }

    @Test func progressUsesManifestSizeAndStaleCallbacksCannotInstallAfterCancel() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        await fixture.store.download()
        let starts = await fixture.downloader.starts
        let first = try #require(starts.first)
        await fixture.downloader.emit(.progress(first.id, bytes: 2, total: -1))
        #expect(fixture.store.state == .downloading(KaraokeModelProgress(bytes: 2, total: 3)))
        await fixture.store.cancel()
        let archive = try fixture.archive(id: first.id)
        await fixture.downloader.emit(.completed(first.id, archive))
        #expect(fixture.store.installed == nil)
        #expect(!FileManager.default.fileExists(atPath: archive.path(percentEncoded: false)))
    }

    @Test func deleteRemovesInstalledAndPartialFilesAndResetsPreference() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        try await fixture.finishDownload()
        let compiled = try #require(fixture.store.installed?.compiledURL)
        await fixture.store.setAllowsCellular(true)
        await fixture.store.delete()
        #expect(fixture.store.state == .notDownloaded)
        #expect(fixture.store.installed == nil)
        #expect(!fixture.store.allowsCellular)
        #expect(!FileManager.default.fileExists(atPath: compiled.path(percentEncoded: false)))
        let next = KaraokeModelStore(
            directory: fixture.directory, downloader: ModelTestDownloader(), installer: fixture.installer)
        await next.restoreLocalState()
        #expect(next.installed == nil)
        #expect(!next.allowsCellular)
    }

    @Test func versionChangeOffersAnUpdateWithoutStartingIt() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        try await fixture.finishDownload()
        await fixture.reply.setManifest(modelTestManifest(version: "htdemucs-ane-2"))
        await fixture.load()
        #expect(fixture.store.state == .updateAvailable(version: "htdemucs-ane-2"))
        let starts = await fixture.downloader.starts
        #expect(starts.count == 1)
        try await fixture.finishDownload()
        #expect(fixture.store.state == .ready(version: "htdemucs-ane-2"))
    }

    @Test func cellularPreferenceIsOptInAndSurvivesReload() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        #expect(!fixture.store.allowsCellular)
        await fixture.store.setAllowsCellular(true)
        let nextDownloader = ModelTestDownloader()
        let next = KaraokeModelStore(
            directory: fixture.directory, downloader: nextDownloader, installer: fixture.installer)
        await next.refresh(service: fixture.service, session: fixture.server.session)
        #expect(next.allowsCellular)
        await next.download()
        let starts = await nextDownloader.starts
        #expect(starts.first?.request.allowsExpensiveNetworkAccess == true)
        #expect(starts.first?.request.allowsConstrainedNetworkAccess == false)
    }

    @Test func restoredCompletionCanArriveWhileConnecting() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        await fixture.store.download()
        let starts = await fixture.downloader.starts
        let first = try #require(starts.first)
        let archive = try fixture.archive(id: first.id)
        let nextDownloader = ModelTestDownloader()
        await nextDownloader.completeOnConnect(id: first.id, archive: archive)
        let next = KaraokeModelStore(
            directory: fixture.directory, downloader: nextDownloader, installer: fixture.installer)
        await next.restoreLocalState()
        #expect(next.state == .ready(version: "htdemucs-ane-1"))
        #expect(next.installed != nil)
        let installs = await fixture.installer.installCount
        #expect(installs == 1)
    }

    @Test func sectionVisibilityRequiresACapabilityOrAnInstalledModel() {
        #expect(!KaraokeModelStore.showsSection(supportsDownload: false, isInstalled: false))
        #expect(KaraokeModelStore.showsSection(supportsDownload: true, isInstalled: false))
        #expect(KaraokeModelStore.showsSection(supportsDownload: false, isInstalled: true))
        #expect(KaraokeModelStore.showsSection(supportsDownload: true, isInstalled: true))
    }

    @Test func backgroundCompletionWaitsForInstalledStateAndFinishedEvents() async throws {
        let fixture = try ModelStoreFixture()
        defer { fixture.removeFiles() }
        await fixture.load()
        await fixture.store.download()
        var completed = false
        await fixture.store.handleBackgroundEvents {
            #expect(fixture.store.state == .ready(version: "htdemucs-ane-1"))
            completed = true
        }
        #expect(!completed)
        let starts = await fixture.downloader.starts
        let last = try #require(starts.last)
        let archive = try fixture.archive(id: last.id)
        await fixture.downloader.emit(.completed(last.id, archive))
        #expect(!completed)
        await fixture.downloader.emit(.finishedBackgroundEvents)
        #expect(completed)
    }
}

@MainActor
private struct ModelStoreFixture {
    let directory: URL
    let downloader: ModelTestDownloader
    let installer: ModelTestInstaller
    let reply: ModelManifestReply
    let server: ServerTestSession
    let service: AllstarrService
    let store: KaraokeModelStore

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "Karaoke store \(UUID().uuidString)", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        downloader = ModelTestDownloader()
        installer = ModelTestInstaller()
        let reply = ModelManifestReply()
        self.reply = reply
        server = ServerTestSession { request in try await reply.response(request) }
        service = AllstarrService(connection: modelTestConnection(server.address), capabilities: modelTestCapabilities)
        store = KaraokeModelStore(directory: directory, downloader: downloader, installer: installer)
    }

    func load() async { await store.refresh(service: service, session: server.session) }

    func finishDownload() async throws {
        await store.download()
        let starts = await downloader.starts
        let last = try #require(starts.last)
        let file = try archive(id: last.id)
        await downloader.emit(.completed(last.id, file))
    }

    func archive(id: UUID) throws -> URL {
        let transfer = directory.appending(path: "Transfer", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: transfer, withIntermediateDirectories: true)
        let url = transfer.appending(path: "\(id.uuidString).aar")
        try Data("abc".utf8).write(to: url)
        return url
    }

    func removeFiles() { try? FileManager.default.removeItem(at: directory) }
}

private actor ModelManifestReply {
    private var manifest = modelTestManifest()
    func setManifest(_ value: KaraokeModelManifest) { manifest = value }

    func response(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        guard let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { throw URLError(.badURL) }
        return (response, try JSONEncoder().encode(manifest))
    }
}

private actor ModelTestDownloader: KaraokeModelDownloading {
    struct Start: Sendable {
        let id: UUID
        let request: URLRequest
        let resumeData: Data?
    }
    private var receive: (@Sendable (KaraokeModelDownloadEvent) async -> Void)?
    private var completion: (UUID, URL)?
    private var resumeData: Data? = Data("saved partial model".utf8)
    private(set) var starts: [Start] = []

    func connect(
        expectedURL: URL, receive: @escaping @Sendable (KaraokeModelDownloadEvent) async -> Void
    ) async -> UUID? {
        self.receive = receive
        if let (id, archive) = completion {
            completion = nil
            await receive(.completed(id, archive))
            return id
        }
        return nil
    }

    func completeOnConnect(id: UUID, archive: URL) { completion = (id, archive) }

    func start(_ request: URLRequest, id: UUID, resumeData: Data?) {
        starts.append(Start(id: id, request: request, resumeData: resumeData))
    }

    func setResumeData(_ data: Data?) { resumeData = data }
    func pause() -> Data? { resumeData }
    func emit(_ event: KaraokeModelDownloadEvent) async { await receive?(event) }
}

private actor ModelTestInstaller: KaraokeModelInstalling {
    private var failsVerification = false
    private var step: (@MainActor @Sendable () -> Void)?
    private(set) var installCount = 0

    func failVerification() { failsVerification = true }
    func observe(_ step: @escaping @MainActor @Sendable () -> Void) { self.step = step }

    func verify(archive: URL, manifest: KaraokeModelManifest) async throws {
        await step?()
        if failsVerification { throw URLError(.cannotDecodeContentData) }
    }

    func install(archive: URL, manifest: KaraokeModelManifest, directory: URL) async throws -> InstalledKaraokeModel {
        await step?()
        installCount += 1
        let previous = try KaraokeModelInstaller.installed(in: directory)
        let compiled = directory.appending(
            path: "\(manifest.version)/HTDemucsCore.mlmodelc", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: compiled, withIntermediateDirectories: true)
        let installed = InstalledKaraokeModel(manifest: manifest, compiledURL: compiled)
        try JSONEncoder().encode(installed).write(to: directory.appending(path: "installed.json"), options: .atomic)
        if let previous { try FileManager.default.removeItem(at: previous.compiledURL.deletingLastPathComponent()) }
        try FileManager.default.removeItem(at: archive)
        return installed
    }
}
