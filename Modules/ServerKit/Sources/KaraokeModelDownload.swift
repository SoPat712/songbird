import Foundation
import Synchronization

enum KaraokeModelDownloadEvent: Sendable {
    case progress(UUID, bytes: Int64, total: Int64)
    case completed(UUID, URL)
    case failed(UUID, message: String, resumeData: Data?)
    case finishedBackgroundEvents
}

protocol KaraokeModelDownloading: Sendable {
    func connect(
        expectedURL: URL, receive: @escaping @Sendable (KaraokeModelDownloadEvent) async -> Void
    ) async -> UUID?
    func start(_ request: URLRequest, id: UUID, resumeData: Data?) async
    func pause() async -> Data?
}

final class KaraokeModelDownload: NSObject, URLSessionDownloadDelegate, KaraokeModelDownloading, Sendable {
    private struct State {
        var session: URLSession?
        var task: URLSessionDownloadTask?
        var expectedURL: URL?
        var receive: (@Sendable (KaraokeModelDownloadEvent) async -> Void)?
        var delivery: Task<Void, Never>?
        var stopped: Set<Int> = []
        var completed: Set<Int> = []
        var lastProgress: ContinuousClock.Instant?
    }

    private let state = Mutex(State())
    private let identifier: String
    private let directory: URL

    init(identifier: String, directory: URL) {
        self.identifier = identifier
        self.directory = directory
    }

    func connect(
        expectedURL: URL, receive: @escaping @Sendable (KaraokeModelDownloadEvent) async -> Void
    ) async -> UUID? {
        let session = state.withLock { value -> URLSession in
            value.expectedURL = expectedURL
            value.receive = receive
            if let session = value.session { return session }
            let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
            configuration.sessionSendsLaunchEvents = true
            configuration.isDiscretionary = false
            // Each request supplies its cellular policy, so changing it doesn't replace a live session.
            configuration.allowsConstrainedNetworkAccess = false
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            value.session = session
            return session
        }
        var restored: URLSessionDownloadTask?
        let tasks = await withCheckedContinuation { continuation in
            session.getAllTasks { continuation.resume(returning: $0) }
        }
        for task in tasks {
            guard let download = task as? URLSessionDownloadTask,
                UUID(uuidString: task.taskDescription ?? "") != nil,
                task.originalRequest?.url == expectedURL, task.state != .completed,
                task.state != .canceling, restored == nil
            else {
                task.cancel()
                continue
            }
            restored = download
        }
        state.withLock { $0.task = restored }
        return restored.flatMap { UUID(uuidString: $0.taskDescription ?? "") }
    }

    func start(_ request: URLRequest, id: UUID, resumeData: Data?) async {
        state.withLock { value in
            guard let session = value.session, request.url == value.expectedURL else { return }
            if let previous = value.task {
                value.stopped.insert(previous.taskIdentifier)
                previous.cancel()
            }
            var resumed: URLSessionDownloadTask?
            if let resumeData {
                let candidate = session.downloadTask(withResumeData: resumeData)
                if let original = candidate.originalRequest ?? candidate.currentRequest, original.url == request.url,
                    original.value(forHTTPHeaderField: "Authorization")
                        == request.value(forHTTPHeaderField: "Authorization"),
                    // Custom headers the listener has since changed must not be sent again from the saved request.
                    (request.allHTTPHeaderFields ?? [:]).allSatisfy({
                        original.value(forHTTPHeaderField: $0.key) == $0.value
                    }),
                    original.allowsCellularAccess == request.allowsCellularAccess,
                    original.allowsExpensiveNetworkAccess == request.allowsExpensiveNetworkAccess,
                    original.allowsConstrainedNetworkAccess == request.allowsConstrainedNetworkAccess
                {
                    resumed = candidate
                } else {
                    candidate.cancel()
                }
            }
            let task = resumed ?? session.downloadTask(with: request)
            task.taskDescription = id.uuidString
            value.task = task
            value.lastProgress = nil
            task.resume()
        }
    }

    func pause() async -> Data? {
        let task = state.withLock { value -> URLSessionDownloadTask? in
            guard let task = value.task else { return nil }
            value.stopped.insert(task.taskIdentifier)
            value.task = nil
            return task
        }
        guard let task else { return nil }
        return await withCheckedContinuation { continuation in
            task.cancel { data in continuation.resume(returning: data) }
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard let id = UUID(uuidString: downloadTask.taskDescription ?? "") else { return }
        let shouldReport = state.withLock { value in
            let now = ContinuousClock.now
            guard
                totalBytesWritten == totalBytesExpectedToWrite || value.lastProgress == nil
                    || value.lastProgress!.duration(to: now) >= .milliseconds(100)
            else { return false }
            value.lastProgress = now
            return true
        }
        guard shouldReport else { return }
        emit(.progress(id, bytes: totalBytesWritten, total: totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = UUID(uuidString: downloadTask.taskDescription ?? "") else { return }
        let expectedURL = state.withLock { $0.expectedURL }
        guard downloadTask.response?.url == expectedURL,
            let response = downloadTask.response as? HTTPURLResponse,
            response.statusCode == 200 || response.statusCode == 206
        else {
            finish(
                downloadTask,
                event: .failed(
                    id, message: String(localized: "The model download was refused by the server."), resumeData: nil))
            return
        }
        do {
            // URLSession removes its temporary file when this delegate returns.
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let archive = directory.appending(path: "\(id.uuidString).aar")
            try? FileManager.default.removeItem(at: archive)
            try FileManager.default.moveItem(at: location, to: archive)
            finish(downloadTask, event: .completed(id, archive))
        } catch {
            finish(downloadTask, event: .failed(id, message: error.localizedDescription, resumeData: nil))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let ignored = state.withLock { value in
            let stopped = value.stopped.remove(task.taskIdentifier) != nil
            let completed = value.completed.remove(task.taskIdentifier) != nil
            if value.task?.taskIdentifier == task.taskIdentifier { value.task = nil }
            return stopped || completed
        }
        guard !ignored, let error, let id = UUID(uuidString: task.taskDescription ?? "") else { return }
        emit(
            .failed(
                id, message: error.localizedDescription,
                resumeData: (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data))
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        request.url == state.withLock({ $0.expectedURL }) ? request : nil
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        emit(.finishedBackgroundEvents)
    }

    private func finish(_ task: URLSessionTask, event: KaraokeModelDownloadEvent) {
        state.withLock { _ = $0.completed.insert(task.taskIdentifier) }
        emit(event)
    }

    private func emit(_ event: KaraokeModelDownloadEvent) {
        state.withLock { value in
            guard let receive = value.receive else { return }
            let previous = value.delivery
            value.delivery = Task {
                await previous?.value
                await receive(event)
            }
        }
    }
}
