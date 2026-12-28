import AppIntents
import Foundation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels

/// Connects background playback intents to the same player used by the app's screens.
@MainActor
final class SongbirdIntentRuntime {
    static let shared = SongbirdIntentRuntime()
    private(set) var accounts: AccountManager?
    private(set) var player: PlayerController?
    private(set) var pins: PinnedPlaylists?
    /// The main screen's song facts, so a song Siri saves shows as saved there too.
    weak var itemFacts: ItemFactsStore?
    private var writer: WidgetSnapshotWriter?
    private var loadSession: (@MainActor @Sendable () async -> Void)?
    private var loadingSession: Task<Void, Never>?
    private var launchLoadRequested = false
    let playbackCoordinator = LibraryPlaybackCoordinator()

    func prepare(loadingSession: @escaping @MainActor @Sendable () async -> Void) {
        loadSession = loadingSession
        if launchLoadRequested { startLoadingSession() }
    }

    /// Background launches need the session even when SwiftUI never creates a window.
    func startLoadingSession() {
        launchLoadRequested = true
        guard loadingSession == nil, let loadSession else { return }
        loadingSession = Task {
            await loadSession()
            loadingSession = nil
        }
    }

    func configure(
        accounts: AccountManager, player: PlayerController, pins: PinnedPlaylists, writer: WidgetSnapshotWriter
    ) {
        self.accounts = accounts
        self.player = player
        self.pins = pins
        self.writer = writer
        if #available(iOS 27.0, *) { SiriNowPlaying.start() }
    }

    func ready() async throws -> (AccountManager, PlayerController) { try await ready(needsServer: true) }

    /// The player with its saved queue back, for what needs no server: pausing or skipping downloads in a dead spot
    /// waited for the server check and then failed.
    func readyPlayer() async throws -> PlayerController {
        let (_, player) = try await ready(needsServer: false)
        await player.waitForQueueRestoration()
        return player
    }

    private func ready(needsServer: Bool) async throws -> (AccountManager, PlayerController) {
        startLoadingSession()
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        var requestedAccounts: AccountManager?
        while true {
            try Task.checkCancellation()
            if let accounts, let player {
                if accounts.isLoaded {
                    guard let accountID = accounts.currentAccountId,
                        !accounts.pendingSignOuts.contains(accountID)
                    else { throw PlaybackIntentError.signedOut }
                    if player.accountId == accountID,
                        !needsServer || accounts.currentMusicConnection != nil
                            || accounts.currentReachability.isResolved
                    {
                        return (accounts, player)
                    }
                } else if requestedAccounts !== accounts {
                    requestedAccounts = accounts
                    // Shared launch work can finish for the app even after this request's deadline.
                    Task { await accounts.load(waitForCapabilityRefresh: false) }
                } else if accounts.loadFailed {
                    throw PlaybackIntentError.unavailable
                }
            }
            guard ContinuousClock.now < deadline else { throw PlaybackIntentError.unavailable }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func publish() async { await writer?.flush() }

    func isCurrent(_ id: UUID, connection: MusicAccountConnection) -> Bool {
        accounts?.currentAccountId == id && accounts?.currentMusicConnection?.baseURL == connection.baseURL
            && accounts?.currentMusicConnection?.userId == connection.userId
    }
}

enum PlaybackIntentError: LocalizedError {
    case unavailable, signedOut, offline, empty, nothingPlaying, unsupported

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "Open Songbird to set up playback.")
        case .signedOut: String(localized: "Sign in to a music server in Songbird first.")
        case .offline: String(localized: "Your music server is unavailable. Try again when it is connected.")
        case .empty: String(localized: "There are no songs to play.")
        case .nothingPlaying: String(localized: "Nothing is playing in Songbird.")
        case .unsupported: String(localized: "Songbird can't do that here.")
        }
    }
}

/// Sets playback to what a widget's button or Control Center's toggle says. The matching declaration in the widget
/// extension dispatches execution to this app process.
struct SetPlaybackIntent: AudioPlaybackIntent, SetValueIntent {
    static let title: LocalizedStringResource = "Set Playback"
    /// Only the widget's and Control Center's: Siri pauses and resumes any app by itself.
    static let isDiscoverable = false
    @Parameter(title: LocalizedStringResource("Playing", comment: "Whether audio playback is active.")) var value: Bool

    init() {}
    init(value: Bool) { self.value = value }

    @MainActor
    func perform() async throws -> some IntentResult {
        let player = try await SongbirdIntentRuntime.shared.readyPlayer()
        if value {
            guard player.currentTrack != nil else { throw PlaybackIntentError.nothingPlaying }
            player.resume()
        } else {
            player.notePause(askedBy: "a widget or Control Center")
            player.pause()
        }
        await SongbirdIntentRuntime.shared.publish()
        return .result()
    }
}
