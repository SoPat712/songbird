import AVFAudio
import CarPlay
import UIKit

/// Whether the iPhone is connected to CarPlay. The sound goes to the car's own port all the while, also with another
/// app on the car's screen; Songbird's own scene there says so too, for a car whose sound goes somewhere else.
///
/// A connection that drops is given a few seconds: wireless CarPlay is back by itself, and what ended with it couldn't
/// start again with the phone locked.
@MainActor
final class CarPresence {
    static let patience: Duration = .seconds(8)

    private(set) var isConnected = false
    private let changed: () -> Void
    private var asking: Task<Void, Never>?
    private var leaving: Task<Void, Never>?
    private var extraTime = UIBackgroundTaskIdentifier.invalid

    /// Lasts as long as the app.
    init(changed: @escaping () -> Void) {
        self.changed = changed
        for name in [
            AVAudioSession.routeChangeNotification, UIScene.willConnectNotification, UIScene.didDisconnectNotification,
        ] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        refresh()
    }

    private func refresh() {
        // The newest question has the newest answer. It comes from another process, so not on the main thread.
        asking?.cancel()
        asking = Task {
            let isCarAudio = await Task.detached {
                AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
            }.value
            guard !Task.isCancelled else { return }
            if isCarAudio || UIApplication.shared.connectedScenes.contains(where: { $0 is CPTemplateApplicationScene })
            {
                arrive()
            } else if isConnected, leaving == nil {
                leave()
            }
        }
    }

    private func arrive() {
        leaving?.cancel()
        leaving = nil
        endExtraTime()
        guard !isConnected else { return }
        isConnected = true
        changed()
    }

    private func leave() {
        // Unplugged, the music pauses, and iOS would stop the app before the wait is over.
        extraTime = UIApplication.shared.beginBackgroundTask(withName: "Left the car") { [weak self] in
            MainActor.assumeIsolated { self?.endExtraTime() }
        }
        leaving = Task {
            do { try await Task.sleep(for: Self.patience) } catch { return }
            isConnected = false
            changed()
            // What ends now does so in another process.
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            leaving = nil
            endExtraTime()
        }
    }

    private func endExtraTime() {
        guard extraTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(extraTime)
        extraTime = .invalid
    }
}
