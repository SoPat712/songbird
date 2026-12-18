import Intents
import Player
import ServerKit
import SongbirdModels
import UIKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    private let playMedia = SiriPlayMediaHandler()
    private let mediaAffinity = SiriMediaAffinityHandler()
    private let addMedia = SiriAddMediaHandler()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        OfflineGate.install()
        SongbirdIntentRuntime.shared.startLoadingSession()
        #if DEBUG
        DebugInterruptionSimulator.startIfRequested()
        DebugStemsLoad.startIfRequested()
        // A route opened to be driven by touch has no tour to start the probe, so it counts from launch.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugRoute") { DebugHitchProbe.startIfRequested() }
        #endif
        let deviceName = UIDevice.current.name
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        Task { await DownloadManager.shared.resumeBackgroundDownloads(deviceName: deviceName, version: version) }
        Task { await KaraokeModelStores.shared.restoreBackgroundSessions() }
        return true
    }

    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        let completion = DownloadBackgroundCompletion(completionHandler)
        if KaraokeModelStores.shared.handleBackgroundEvents(identifier: identifier, completion: { completion.finish() })
        {
            return
        }
        DownloadManager.shared.handleBackgroundEvents(identifier: identifier) { completion.finish() }
    }

    /// Siri's media requests are handled here in the app, not in an extension.
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        switch intent {
        case is INPlayMediaIntent: return playMedia
        case is INUpdateMediaAffinityIntent: return mediaAffinity
        case is INAddMediaIntent: return addMedia
        default: return nil
        }
    }

    /// A play request answered `.handleInApp` arrives here, where the system lets a background app start audio.
    func application(
        _ application: UIApplication, handle intent: INIntent,
        completionHandler: @escaping (INIntentResponse) -> Void
    ) {
        guard let intent = intent as? INPlayMediaIntent else {
            completionHandler(INIntentResponse())
            return
        }
        let request = SiriIntentMedia.playRequest(intent)
        let completion = SiriPlaybackCompletion(completionHandler)
        Task { @MainActor in
            completion.finish(await SiriPlayMediaHandler.play(request))
        }
    }
}

@MainActor
private final class SiriPlaybackCompletion {
    private var action: ((INIntentResponse) -> Void)?

    init(_ action: @escaping (INIntentResponse) -> Void) { self.action = action }

    func finish(_ response: INIntentResponse) {
        let action = action
        self.action = nil
        action?(response)
    }
}

@MainActor
private final class DownloadBackgroundCompletion {
    private var action: (() -> Void)?

    init(_ action: @escaping () -> Void) { self.action = action }

    func finish() {
        let action = action
        self.action = nil
        action?()
    }
}
