import Foundation

@MainActor
final class SettingsUpdateDebouncer {
    private var task: Task<Void, Never>?
    private var pendingUpdate: (@MainActor () -> Void)?

    var hasPendingUpdate: Bool { pendingUpdate != nil }

    func schedule(_ update: @escaping @MainActor () -> Void) {
        pendingUpdate = update
        guard task == nil else { return }
        // Keep applying the latest drag value while the finger is moving.
        task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        let update = pendingUpdate
        cancel()
        update?()
    }

    func cancel() {
        task?.cancel()
        task = nil
        pendingUpdate = nil
    }
}
