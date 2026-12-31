import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels
import Synchronization

enum DownloadTransportEvent: Sendable {
    case progress(DownloadTaskID, bytes: Int64, expected: Int64)
    /// A whole file, with the media type the server named it by when it sent one.
    case completed(DownloadTaskID, file: URL, bytes: Int64, contentType: String? = nil)
    case failed(DownloadTaskID, resumeData: Data?, retryable: Bool)
    /// The transfer was running and got nothing for too long, so it was stopped to be started again. It says
    /// nothing about the song.
    case stalled(DownloadTaskID, resumeData: Data?)
    /// The server answered with an HTTP status instead of the file, and with how long to wait when it said so
    /// (`Retry-After`, in seconds).
    case refused(DownloadTaskID, status: Int, retryAfter: TimeInterval?)
    case finishedBackgroundEvents
}

protocol DownloadTransport: Sendable {
    func setSecurityPolicy(_ policy: TransportSecurityPolicy, for accountId: UUID) async
    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async
    func restore() async -> [DownloadTaskID]
    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async
    func cancel(_ id: DownloadTaskID) async -> Data?
    func setSuspended(_ suspended: Bool) async
}

extension DownloadTransport {
    // Test transports that do not perform requests need no policy installation.
    func setSecurityPolicy(_ policy: TransportSecurityPolicy, for accountId: UUID) async {}
}

final class BackgroundDownloadTransport: NSObject, URLSessionDownloadDelegate, Sendable, DownloadTransport {
    static let identifier = (Bundle.main.bundleIdentifier ?? "me.joshpatra.songbird") + ".downloads"

    private struct State {
        var session: URLSession?
        var handler: (@Sendable (DownloadTransportEvent) async -> Void)?
        var delivery: Task<Void, Never>?
        var suspended = false
        /// When transfers were paused, to tell a long pause from a short one when they go on.
        var suspendedAt: ContinuousClock.Instant?
        var tasks: [DownloadTaskID: URLSessionDownloadTask] = [:]
        var cancelled: Set<DownloadTaskID> = []
        var securityPolicies: [UUID: TransportSecurityPolicy] = [:]
        var finishedTasks: Set<Int> = []
        var stallWatch: DownloadStallWatch
        /// Downloads the watchdog stopped, by task identifier, until their resume data and completion are both in.
        var stalls: [Int: Stall] = [:]
        var watchdog: Task<Void, Never>?
        #if DEBUG
        var networkStarts: [Int: ContinuousClock.Instant] = [:]
        var networkMetrics: Set<Int> = []
        #endif

        /// Keeps a stall until it's ready to report, then hands it back once.
        mutating func settle(_ stall: Stall, task: Int) -> Stall? {
            guard stall.hasResumeData, stall.hasCompleted else {
                stalls[task] = stall
                return nil
            }
            stalls[task] = nil
            return stall
        }
    }

    /// A download the watchdog stopped. URLSession hands over its resume data and reports its completion in either
    /// order, so it's reported as a retryable failure once, when both are in.
    private struct Stall {
        let id: DownloadTaskID
        var resumeData: Data?
        var hasResumeData = false
        var hasCompleted = false
    }

    private let state: Mutex<State>
    private let stagingDirectory: URL
    private let makeConfiguration: @Sendable () -> URLSessionConfiguration
    private let stallCheckInterval: Duration?

    /// - Parameters:
    ///   - stallCheckInterval: How often running downloads are checked for bytes, or nil for no watchdog.
    ///   - stallChecks: Checks in a row without a new byte before a running download is restarted.
    init(
        directory: URL,
        configuration: @escaping @Sendable () -> URLSessionConfiguration = {
            URLSessionConfiguration.background(withIdentifier: BackgroundDownloadTransport.identifier)
        },
        stallCheckInterval: Duration? = .seconds(10),
        stallChecks: Int = 4
    ) throws {
        stagingDirectory = directory.appending(path: ".incoming", directoryHint: .isDirectory)
        makeConfiguration = configuration
        self.stallCheckInterval = stallCheckInterval
        state = Mutex(State(stallWatch: DownloadStallWatch(quietChecks: stallChecks)))
        // Files that arrived but weren't recorded when the app last ended: their songs download again, and these
        // stayed for good, uncounted.
        try? FileManager.default.removeItem(at: stagingDirectory)
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        super.init()
    }

    deinit {
        state.withLock { $0.watchdog?.cancel() }
    }

    func setSecurityPolicy(_ policy: TransportSecurityPolicy, for accountId: UUID) async {
        state.withLock { $0.securityPolicies[accountId] = policy }
    }

    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {
        let needsSession = state.withLock { value in
            value.handler = handler
            return value.session == nil
        }
        guard needsSession else { return }
        let configuration = makeConfiguration()
        if configuration.identifier != nil {
            configuration.sessionSendsLaunchEvents = true
            configuration.isDiscretionary = false
        }
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = 3
        let queue = OperationQueue()
        queue.name = "me.joshpatra.songbird.download-delegate"
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        state.withLock { $0.session = session }
        startWatchdog()
    }

    func restore() async -> [DownloadTaskID] {
        let tasks = await knownTasks()
        return tasks.compactMap { task in
            guard let id = DownloadTaskID(description: task.taskDescription),
                let downloadTask = task as? URLSessionDownloadTask
            else {
                task.cancel()
                return nil
            }
            guard isAllowed(task, id: id), !isFinished(task) else {
                rejectSecurity(task)
                return nil
            }
            state.withLock { $0.tasks[id] = downloadTask }
            return id
        }
    }

    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {
        guard isAllowed([request.url], id: id) else {
            emit(.failed(id, resumeData: nil, retryable: false))
            return
        }
        let resumed = resumedTask(resumeData, for: request, id: id)
        state.withLock { value in
            guard value.cancelled.remove(id) == nil, let session = value.session else {
                resumed?.cancel()
                return
            }
            // Resume data is opaque and may contain a different original or redirected URL, so a task made from it
            // is used only when it asks for exactly this request and its addresses pass the account's policy.
            // Otherwise the download restarts with the validated explicit request.
            let task = resumed ?? session.downloadTask(with: request)
            task.taskDescription = id.description
            value.tasks[id] = task
            #if DEBUG
            value.networkStarts[task.taskIdentifier] = .now
            #endif
            if !value.suspended { task.resume() }
        }
    }

    func cancel(_ id: DownloadTaskID) async -> Data? {
        var downloadTask = state.withLock { value in
            value.cancelled.insert(id)
            return value.tasks[id]
        }
        if downloadTask == nil {
            for task in await tasks() where DownloadTaskID(description: task.taskDescription) == id {
                if let task = task as? URLSessionDownloadTask {
                    downloadTask = task
                    break
                }
                task.cancel()
            }
        }
        guard let downloadTask else { return nil }
        downloadTask.cancel()
        return nil
    }

    /// A pause this long has outlived the connections the transfers were on.
    static let staleAfter: Duration = .seconds(10)

    func setSuspended(_ suspended: Bool) async {
        let paused = state.withLock { value -> Duration? in
            let now = ContinuousClock.now
            if suspended {
                if !value.suspended { value.suspendedAt = now }
                value.suspended = true
                return nil
            }
            let since = value.suspendedAt
            value.suspendedAt = nil
            value.suspended = false
            return since.map { $0.duration(to: now) }
        }
        // After the server or the network was gone for a while, a paused transfer's connection is dead, and the
        // background session would sit on it until it noticed: after a 25 s cut the queue took two minutes to move
        // again even with the watchdog (simulator). Each one is stopped with its resume data instead
        // and goes again at once, from where it was.
        let restarts = (paused ?? .zero) >= Self.staleAfter
        let tasks = await knownTasks()
        for task in tasks {
            guard let id = DownloadTaskID(description: task.taskDescription), isAllowed(task, id: id) else {
                rejectSecurity(task)
                continue
            }
            guard !isFinished(task) else { continue }
            let restart = state.withLock { value -> URLSessionDownloadTask? in
                if value.suspended, task.state == .running {
                    task.suspend()
                } else if !value.suspended, task.state == .suspended {
                    if restarts, let download = task as? URLSessionDownloadTask,
                        value.stalls[task.taskIdentifier] == nil
                    {
                        value.stalls[task.taskIdentifier] = Stall(id: id)
                        return download
                    }
                    task.resume()
                }
                return nil
            }
            if let restart { stopWithResumeData(restart) }
        }
    }

    /// Doesn't wait for the resume data, so the other transfers go on at once.
    private func stopWithResumeData(_ task: URLSessionDownloadTask) {
        task.cancel(byProducingResumeData: { [weak self] data in
            self?.stallResumeDataArrived(data, task: task)
        })
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard let id = DownloadTaskID(description: downloadTask.taskDescription) else { return }
        guard isAllowed(downloadTask, id: id) else {
            rejectSecurity(downloadTask)
            return
        }
        guard !isFinished(downloadTask) else { return }
        emit(.progress(id, bytes: totalBytesWritten, expected: totalBytesExpectedToWrite))
    }

    /// Lets through a server whose certificate the listener chose to trust, and leaves every other to iOS
    /// (`ServerTrust`). iOS asks while the app runs; for a download it carries on by itself it wakes the app
    /// to ask.
    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        ServerTrust.shared.answer(challenge, completionHandler: completionHandler)
    }

    // Background URLSessions follow redirects without this callback. This protects
    // configurations that invoke it; final-URL checks cannot prevent a background
    // session from already sending a redirected request to an unapproved HTTP host,
    // nor from carrying the request's headers to another host.
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let id = DownloadTaskID(description: task.taskDescription),
            isAllowed(task, id: id), isAllowed([response.url, request.url], id: id),
            !isFinished(task)
        else {
            rejectSecurity(task)
            return nil
        }
        // The account's headers, which are all a download's request carries, were meant for the server alone.
        let original = task.originalRequest
        return RedirectHeaders.request(
            request, from: original?.url, withholding: (original?.allHTTPHeaderFields ?? [:]).keys
        )
    }

    /// Whether a content type is text for reading rather than a song.
    static func isPage(_ mimeType: String) -> Bool {
        let type = mimeType.lowercased()
        return type.hasPrefix("text/")
            || ["application/json", "application/xml", "application/xhtml+xml"].contains(type)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = DownloadTaskID(description: downloadTask.taskDescription) else { return }
        guard !isFinished(downloadTask) else { return }
        guard isAllowed(downloadTask, id: id), isAllowed([downloadTask.response?.url], id: id) else {
            rejectSecurity(downloadTask)
            return
        }
        if let response = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            // What was saved is the server's error page. The engine decides what the status means for the song.
            let retryAfter = NetworkRetryPolicy.retryAfter(response.value(forHTTPHeaderField: "Retry-After"))
            finish(.refused(id, status: response.statusCode, retryAfter: retryAfter), task: downloadTask)
            return
        }
        // A Subsonic server's error, or a public Wi-Fi's sign-in page, also arrives as a success.
        if let type = downloadTask.response?.mimeType, Self.isPage(type) {
            finish(.failed(id, resumeData: nil, retryable: true), task: downloadTask)
            return
        }
        do {
            // The session deletes its temporary file when this delegate call returns.
            let staged = stagingDirectory.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: location, to: staged)
            let bytes = (try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            guard bytes > 0 else {
                try? FileManager.default.removeItem(at: staged)
                finish(.failed(id, resumeData: nil, retryable: true), task: downloadTask)
                return
            }
            AllstarrPlaybackRequests.note(downloadTask.response)
            let contentType = downloadTask.response?.mimeType
            if !finish(.completed(id, file: staged, bytes: bytes, contentType: contentType), task: downloadTask) {
                try? FileManager.default.removeItem(at: staged)
            }
        } catch {
            finish(.failed(id, resumeData: nil, retryable: true), task: downloadTask)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        #if DEBUG
        let (startedAt, hasMetrics) = state.withLock { value in
            (
                value.networkStarts.removeValue(forKey: task.taskIdentifier),
                value.networkMetrics.remove(task.taskIdentifier) != nil
            )
        }
        if !hasMetrics { NetworkLog.record(task, startedAt: startedAt) }
        #endif
        guard let id = DownloadTaskID(description: task.taskDescription) else { return }
        let (wasFinished, wasStalled, settled) = state.withLock { value -> (Bool, Bool, Stall?) in
            value.tasks[id] = nil
            value.cancelled.remove(id)
            let wasFinished = value.finishedTasks.remove(task.taskIdentifier) != nil
            guard var stall = value.stalls[task.taskIdentifier] else { return (wasFinished, false, nil) }
            // A stalled download that finished after all has already reported its file.
            if wasFinished {
                value.stalls[task.taskIdentifier] = nil
                return (true, true, nil)
            }
            stall.hasCompleted = true
            return (false, true, value.settle(stall, task: task.taskIdentifier))
        }
        if let settled { reportStall(settled, task: task) }
        guard !wasFinished, !wasStalled, let error else { return }
        guard isAllowed(task, id: id) else {
            emit(.failed(id, resumeData: nil, retryable: false))
            return
        }
        let failure = error as NSError
        // A transfer cut short can usually pick up where it stopped; the next try checks the data's addresses.
        let resumeData = failure.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        // Only iOS cancels a transfer the engine still waits for, as when the listener swipes the app away: that is no
        // fault of the song's, which was left as failed.
        emit(
            failure.code == NSURLErrorCancelled
                ? .stalled(id, resumeData: resumeData) : .failed(id, resumeData: resumeData, retryable: true))
    }

    #if DEBUG
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        if NetworkLog.record(metrics) {
            state.withLock { _ = $0.networkMetrics.insert(task.taskIdentifier) }
        }
    }
    #endif

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        emit(.finishedBackgroundEvents)
    }

    /// A task that picks up where `resumeData` left off, when it asks for exactly `request` — the same address,
    /// account and network permissions — and its addresses pass the account's policy; otherwise nil, and nothing
    /// has been sent.
    private func resumedTask(
        _ resumeData: Data?, for request: URLRequest, id: DownloadTaskID
    ) -> URLSessionDownloadTask? {
        guard let resumeData, Self.isResumeData(resumeData), let session = state.withLock({ $0.session }) else {
            return nil
        }
        let task = session.downloadTask(withResumeData: resumeData)
        guard let original = task.originalRequest, original.url == request.url,
            original.value(forHTTPHeaderField: "Authorization") == request.value(forHTTPHeaderField: "Authorization"),
            // Custom headers the listener has since changed must not be sent again from the saved request.
            (request.allHTTPHeaderFields ?? [:]).allSatisfy({ original.value(forHTTPHeaderField: $0.key) == $0.value }),
            original.allowsCellularAccess == request.allowsCellularAccess,
            original.allowsExpensiveNetworkAccess == request.allowsExpensiveNetworkAccess,
            isAllowed(task, id: id)
        else {
            // Never resumed and without a description, so its cancellation reaches no download.
            task.cancel()
            return nil
        }
        return task
    }

    /// URLSession writes resume data as a property list; anything else could only fail the task made from it.
    static func isResumeData(_ data: Data) -> Bool {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any]
    }

    private func startWatchdog() {
        guard let interval = stallCheckInterval else { return }
        let watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self else { return }
                self.restartStalledDownloads()
            }
        }
        state.withLock { value in
            value.watchdog?.cancel()
            value.watchdog = watchdog
        }
    }

    /// Stops downloads that are running and got nothing for several checks, keeping their resume data, so the
    /// engine tries them again from where they stopped. Paused transfers are never stalled. One that hasn't
    /// received its first byte is given twice as long; it used to be left alone, and a connection cut just after a
    /// song was asked for then held its place in the queue for as long as the background session cared to wait,
    /// with every later song behind it (four minutes and counting in the simulator).
    private func restartStalledDownloads() {
        let stalled = state.withLock { value -> [(DownloadTaskID, URLSessionDownloadTask)] in
            guard !value.suspended else {
                value.stallWatch.reset()
                return []
            }
            var running: [Int: Int64] = [:]
            var downloads: [Int: (DownloadTaskID, URLSessionDownloadTask)] = [:]
            for (id, task) in value.tasks where task.state == .running {
                let identifier = task.taskIdentifier
                guard !value.finishedTasks.contains(identifier), value.stalls[identifier] == nil else { continue }
                running[identifier] = task.countOfBytesReceived
                downloads[identifier] = (id, task)
            }
            let stalled = value.stallWatch.check(running).compactMap { downloads[$0] }
            for (id, task) in stalled { value.stalls[task.taskIdentifier] = Stall(id: id) }
            return stalled
        }
        for (_, task) in stalled {
            task.cancel(byProducingResumeData: { [weak self] data in
                self?.stallResumeDataArrived(data, task: task)
            })
        }
    }

    private func stallResumeDataArrived(_ data: Data?, task: URLSessionTask) {
        let settled = state.withLock { value -> Stall? in
            guard var stall = value.stalls[task.taskIdentifier] else { return nil }
            stall.resumeData = data
            stall.hasResumeData = true
            return value.settle(stall, task: task.taskIdentifier)
        }
        if let settled { reportStall(settled, task: task) }
    }

    /// Reports a stalled download as a failure worth another try, with its resume data while its addresses pass.
    private func reportStall(_ stall: Stall, task: URLSessionTask) {
        guard isAllowed(task, id: stall.id) else {
            emit(.failed(stall.id, resumeData: nil, retryable: false))
            return
        }
        emit(.stalled(stall.id, resumeData: stall.resumeData))
    }

    private func tasks() async -> [URLSessionTask] {
        guard let session = state.withLock({ $0.session }) else { return [] }
        return await withCheckedContinuation { continuation in
            session.getAllTasks { continuation.resume(returning: $0) }
        }
    }

    /// The session's list omits tasks created but never resumed (queued while suspended), so
    /// include the ones this transport started; otherwise they would never resume or be checked.
    private func knownTasks() async -> [URLSessionTask] {
        var tasks = await tasks()
        let listed = Set(tasks.map(\.taskIdentifier))
        let started = state.withLock { Array($0.tasks.values) }
        tasks += started.filter { !listed.contains($0.taskIdentifier) && $0.state != .completed }
        return tasks
    }

    private func isAllowed(_ task: URLSessionTask, id: DownloadTaskID) -> Bool {
        isAllowed([task.originalRequest?.url, task.currentRequest?.url], id: id)
    }

    private func isAllowed(_ urls: [URL?], id: DownloadTaskID) -> Bool {
        guard let policy = state.withLock({ $0.securityPolicies[id.accountId] }) else { return false }
        do {
            for url in urls {
                guard let url else { return false }
                try policy.validate(url)
            }
            return true
        } catch {
            return false
        }
    }

    private func isFinished(_ task: URLSessionTask) -> Bool {
        state.withLock { $0.finishedTasks.contains(task.taskIdentifier) }
    }

    private func rejectSecurity(_ task: URLSessionTask) {
        if let id = DownloadTaskID(description: task.taskDescription) {
            finish(.failed(id, resumeData: nil, retryable: false), task: task)
        }
        task.cancel()
    }

    @discardableResult
    private func finish(_ event: DownloadTransportEvent, task: URLSessionTask) -> Bool {
        guard state.withLock({ $0.finishedTasks.insert(task.taskIdentifier).inserted }) else { return false }
        emit(event)
        return true
    }

    private func emit(_ event: DownloadTransportEvent) {
        state.withLock { value in
            let previous = value.delivery
            let handler = value.handler
            value.delivery = Task {
                await previous?.value
                await handler?(event)
            }
        }
    }
}
