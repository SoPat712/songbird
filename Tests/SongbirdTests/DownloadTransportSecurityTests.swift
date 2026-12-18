import Foundation
import ServerKit
import Testing

@testable import Player

@Suite(.patientLimit)
struct DownloadTransportSecurityTests {
    @Test(arguments: ["http://music.example.com/audio", "ftp://music.example.com/audio", "/relative/audio"])
    func rejectsUnapprovedOrMalformedInitialURLs(address: String) async throws {
        let fixture = try DownloadSecurityFixture()
        defer { fixture.cleanUp() }
        let id = DownloadTaskID(accountId: UUID(), itemId: "song")
        await fixture.install([id.accountId: TransportSecurityPolicy()])
        var events = fixture.events.makeAsyncIterator()

        let request = URLRequest(url: try #require(URL(string: address)))
        await fixture.transport.start(request, id: id, resumeData: nil)

        expectSecurityFailure(await events.next(), id: id)
    }

    @Test func rejectsMissingAccountPolicyAndMissingInitialURL() async throws {
        let fixture = try DownloadSecurityFixture()
        defer { fixture.cleanUp() }
        let id = DownloadTaskID(accountId: UUID(), itemId: "song")
        await fixture.install([:])
        var events = fixture.events.makeAsyncIterator()
        var request = URLRequest(url: try #require(URL(string: "https://music.example.com/audio")))

        await fixture.transport.start(request, id: id, resumeData: nil)
        expectSecurityFailure(await events.next(), id: id)
        await fixture.transport.setSecurityPolicy(TransportSecurityPolicy(), for: id.accountId)
        request.url = nil
        await fixture.transport.start(request, id: id, resumeData: nil)
        expectSecurityFailure(await events.next(), id: id)
    }

    @Test func redirectConsentBelongsToTheTaskAccountAndExactHost() async throws {
        let fixture = try DownloadSecurityFixture()
        defer { fixture.cleanUp() }
        let approvedAccount = UUID()
        let otherAccount = UUID()
        await fixture.install([
            approvedAccount: TransportSecurityPolicy(approvedInsecureHTTPHosts: ["music.example.com"]),
            otherAccount: TransportSecurityPolicy(),
        ])
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let original = try #require(URL(string: "https://music.example.com/audio"))
        let response = try #require(
            HTTPURLResponse(url: original, statusCode: 307, httpVersion: nil, headerFields: nil))
        let approved = URLRequest(url: try #require(URL(string: "http://music.example.com:8096/redirect")))
        let unapproved = URLRequest(url: try #require(URL(string: "http://other.example.com/redirect")))
        let local = URLRequest(url: try #require(URL(string: "http://nas.local/audio")))
        let secure = URLRequest(url: try #require(URL(string: "https://other.example.com/audio")))

        for request in [approved, local, secure] {
            let task = session.downloadTask(with: original)
            task.taskDescription = DownloadTaskID(accountId: approvedAccount, itemId: UUID().uuidString).description
            #expect(
                await fixture.transport.urlSession(
                    session, task: task, willPerformHTTPRedirection: response, newRequest: request) == request)
        }
        for (account, request) in [(approvedAccount, unapproved), (otherAccount, approved)] {
            let task = session.downloadTask(with: original)
            task.taskDescription = DownloadTaskID(accountId: account, itemId: UUID().uuidString).description
            #expect(
                await fixture.transport.urlSession(
                    session, task: task, willPerformHTTPRedirection: response, newRequest: request) == nil)
        }
    }

    @Test func refusedRedirectCannotStageAFileOrEmitAnotherTerminalEvent() async throws {
        let fixture = try DownloadSecurityFixture()
        defer { fixture.cleanUp() }
        let id = DownloadTaskID(accountId: UUID(), itemId: "song")
        await fixture.install([id.accountId: TransportSecurityPolicy()])
        var events = fixture.events.makeAsyncIterator()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let original = try #require(URL(string: "https://music.example.com/audio"))
        let task = session.downloadTask(with: original)
        task.taskDescription = id.description
        let response = try #require(
            HTTPURLResponse(url: original, statusCode: 307, httpVersion: nil, headerFields: nil))
        let redirected = URLRequest(url: try #require(URL(string: "http://music.example.com/audio")))
        let temporary = fixture.directory.appending(path: "temporary-audio")
        try Data([1, 2, 3]).write(to: temporary)

        #expect(
            await fixture.transport.urlSession(
                session, task: task, willPerformHTTPRedirection: response, newRequest: redirected) == nil)
        fixture.transport.urlSession(session, downloadTask: task, didFinishDownloadingTo: temporary)
        fixture.transport.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
        fixture.transport.urlSessionDidFinishEvents(forBackgroundURLSession: session)

        expectSecurityFailure(await events.next(), id: id)
        guard case .finishedBackgroundEvents? = await events.next() else {
            Issue.record("Expected exactly one terminal event after refusing a redirect")
            return
        }
        #expect(FileManager.default.fileExists(atPath: temporary.path(percentEncoded: false)))
        #expect(
            try FileManager.default.contentsOfDirectory(
                atPath: fixture.directory.appending(path: ".incoming").path(percentEncoded: false)
            ).isEmpty)
    }

    @Test func missingFinalResponseURLFailsBeforeStaging() async throws {
        let fixture = try DownloadSecurityFixture()
        defer { fixture.cleanUp() }
        let id = DownloadTaskID(accountId: UUID(), itemId: "song")
        await fixture.install([id.accountId: TransportSecurityPolicy()])
        var events = fixture.events.makeAsyncIterator()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: try #require(URL(string: "https://music.example.com/audio")))
        task.taskDescription = id.description
        let temporary = fixture.directory.appending(path: "temporary-audio")
        try Data([1, 2, 3]).write(to: temporary)

        fixture.transport.urlSession(session, downloadTask: task, didFinishDownloadingTo: temporary)

        expectSecurityFailure(await events.next(), id: id)
        #expect(FileManager.default.fileExists(atPath: temporary.path(percentEncoded: false)))
    }

    @Test(arguments: [false, true])
    func discardsOpaqueResumeDataAndRevalidatesBeforeRestoreOrResume(resume: Bool) async throws {
        let fixture = try DownloadSecurityFixture()
        defer { fixture.cleanUp() }
        let id = DownloadTaskID(accountId: UUID(), itemId: "song")
        await fixture.install([id.accountId: TransportSecurityPolicy(approvedInsecureHTTPHosts: ["music.example.com"])])
        await fixture.transport.setSuspended(true)
        var events = fixture.events.makeAsyncIterator()
        let request = URLRequest(url: try #require(URL(string: "http://music.example.com/audio")))

        await fixture.transport.start(request, id: id, resumeData: Data("invalid opaque resume blob".utf8))
        #expect(await fixture.transport.restore() == [id])
        await fixture.transport.setSecurityPolicy(TransportSecurityPolicy(), for: id.accountId)
        if resume {
            await fixture.transport.setSuspended(false)
        } else {
            #expect(await fixture.transport.restore().isEmpty)
        }

        expectSecurityFailure(await events.next(), id: id)
    }
}

private struct DownloadSecurityFixture {
    let directory: URL
    let transport: BackgroundDownloadTransport
    let events: AsyncStream<DownloadTransportEvent>
    private let continuation: AsyncStream<DownloadTransportEvent>.Continuation

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(
            path: "download security \(UUID().uuidString)", directoryHint: .isDirectory)
        transport = try BackgroundDownloadTransport(directory: directory, configuration: { .ephemeral })
        let stream = AsyncStream.makeStream(of: DownloadTransportEvent.self)
        events = stream.stream
        continuation = stream.continuation
    }

    func install(_ policies: [UUID: TransportSecurityPolicy]) async {
        for (id, policy) in policies { await transport.setSecurityPolicy(policy, for: id) }
        let continuation = continuation
        await transport.setHandler { event in continuation.yield(event) }
    }

    func cleanUp() {
        continuation.finish()
        try? FileManager.default.removeItem(at: directory)
    }
}

private func expectSecurityFailure(_ event: DownloadTransportEvent?, id: DownloadTaskID) {
    guard case .failed(let actual, let resumeData, let retryable)? = event else {
        Issue.record("Expected a transport security failure")
        return
    }
    #expect(actual == id)
    #expect(resumeData == nil)
    #expect(!retryable)
}
