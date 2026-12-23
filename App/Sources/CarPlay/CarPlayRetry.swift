import Player

/// Loads a tab again while it has nothing to show because its load failed: a moment after the network changes, and
/// every half minute besides. A drive that began in a garage kept "Couldn't load" on Home until the tab was tapped.
@MainActor
final class CarPlayRetry {
    private static let interval = Duration.seconds(30)

    private let load: @MainActor () async -> Void
    private var network: CarPlayObservation<Int>?
    private var waiting: Task<Void, Never>?
    private var isLoading = false

    init(load: @escaping @MainActor () async -> Void) {
        self.load = load
    }

    /// Whether the tab still says that it couldn't load, so a retry behind it leaves the message up.
    var isNeeded: Bool { network != nil }

    func start() {
        guard network == nil else { return }
        let changes = DownloadManager.shared.networkChanges
        network = CarPlayObservation({ DownloadManager.shared.networkChanges }) { [weak self] latest in
            guard latest != changes else { return }
            // The new network answers nothing for its first moment.
            self?.wait(.seconds(1))
        }
        wait(Self.interval)
    }

    /// A load on its way is left to end: it may be the one that brought the rows.
    func stop() {
        network?.cancel()
        network = nil
        waiting?.cancel()
        waiting = nil
    }

    private func wait(_ time: Duration) {
        waiting?.cancel()
        waiting = Task { [weak self] in
            do { try await Task.sleep(for: time) } catch { return }
            self?.ask()
        }
    }

    private func ask() {
        guard isNeeded, !isLoading else { return }
        isLoading = true
        Task { [weak self] in
            await self?.load()
            guard let self else { return }
            self.isLoading = false
            if self.isNeeded { self.wait(Self.interval) }
        }
    }
}
