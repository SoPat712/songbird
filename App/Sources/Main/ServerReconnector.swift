import Player
import ServerKit

/// Keeps the server reachable as the phone moves between networks (songs were stuck on "Waiting for connection"). A
/// song held waiting plays the moment the server check passes again; starting to wait checks afresh instead of
/// trusting a check up to 30 s old; and a network change, or every 30 s while the server can't be reached, looks again
/// among the account's addresses. Owned by the app session, not a view: it was a modifier on the
/// phone's main view, so with Songbird started by CarPlay and the phone's screen never opened, nothing looked for the
/// server again for the whole drive, leaving home Wi-Fi never moved to the outside address, and a song held waiting
/// was never told the server was back.
@MainActor
final class ServerReconnector {
    /// How often the server is looked for while it isn't answering.
    private struct CheckPace: Equatable, Sendable {
        let isNeeded: Bool
        let songIsWaiting: Bool
    }

    private let player: PlayerController
    private let accounts: AccountManager
    private let downloads: DownloadManager
    private var observations: [AnyObject] = []
    private var paceTask: Task<Void, Never>?

    init(player: PlayerController, accounts: AccountManager, downloads: DownloadManager = .shared) {
        self.player = player
        self.accounts = accounts
        self.downloads = downloads
    }

    deinit { paceTask?.cancel() }

    func start() {
        guard observations.isEmpty else { return }
        // Each observation reports its first value at once; only changes after it count, as with `onChange`.
        observations = [
            observation({ [downloads] in downloads.isOffline }) { [weak self] offline in
                if !offline { self?.player.serverIsReachableAgain() }
            },
            observation({ [player] in player.isWaitingForConnection }) { [weak self] waiting in
                if waiting { self?.songIsWaiting() }
            },
            observation({ [downloads] in downloads.networkChanges }) { [weak self] _ in
                Task { await self?.lookForServer() }
            },
            // Opened in Offline mode, the app knows no address that answers, so switching the mode off left it
            // offline until the next look, up to 30 s later.
            observation({ [downloads] in downloads.settings.offlineMode }) { [weak self] isOn in
                if !isOn { Task { await self?.lookForServer() } }
            },
        ]
        let pace = CarPlayObservation({ [weak self] in
            self?.pace ?? CheckPace(isNeeded: false, songIsWaiting: false)
        }) { [weak self] pace in
            self?.keepLooking(at: pace)
        }
        observations.append(pace)
    }

    private var pace: CheckPace {
        CheckPace(
            isNeeded: !downloads.settings.offlineMode
                && (accounts.currentServerKind == .subsonic || downloads.isOffline),
            songIsWaiting: player.isWaitingForConnection
        )
    }

    private func observation<Value: Equatable & Sendable>(
        _ read: @escaping @MainActor () -> Value, changed: @escaping @MainActor (Value) -> Void
    ) -> CarPlayObservation<Value> {
        let first = FirstValue()
        return CarPlayObservation(read) { value in
            guard first.isPast else {
                first.isPast = true
                return
            }
            changed(value)
        }
    }

    @MainActor
    private final class FirstValue {
        var isPast = false
    }

    private func songIsWaiting() {
        Task {
            if accounts.currentServerKind == .subsonic { await lookForServer() } else { await downloads.refresh() }
            // The check has just passed, so the connection isn't what the held song is waiting for.
            if !downloads.isOffline { player.serverAnsweredWhileWaiting() }
        }
    }

    private func keepLooking(at pace: CheckPace) {
        paceTask?.cancel()
        guard pace.isNeeded else { return }
        // A song waiting for its connection is someone listening for the server to come back (often a restart,
        // which leaves the network as it was and so sends no network change): every 5 s then.
        let pause: Duration = pace.songIsWaiting ? .seconds(5) : .seconds(30)
        paceTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: pause) } catch { return }
                guard let self else { return }
                // Off the screen each look only wakes the phone's radio; a song that finds no server asks for one.
                if self.downloads.isInBackground, !self.downloads.isOffline, !pace.songIsWaiting { continue }
                await self.lookForServer()
            }
        }
    }

    /// Looks for the active server after a network change and while reconnecting; home and remote addresses answer
    /// on different networks, so each is tried again.
    private func lookForServer() async {
        guard !downloads.settings.offlineMode, let account = accounts.currentAccount else { return }
        let before = accounts.currentMusicConnection?.baseURL
        let isSubsonic = accounts.serverKind(for: account.id) == .subsonic
        var answered = await accounts.refresh(account, waitForCapabilityRefresh: false, quietly: true)
        if isSubsonic, !answered {
            // These checks are the only sign that a Subsonic server went away, but one missed answer isn't it.
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !downloads.settings.offlineMode, accounts.currentAccountId == account.id else { return }
            answered = await accounts.refresh(account, waitForCapabilityRefresh: false)
        }
        guard accounts.currentAccountId == account.id else { return }
        if isSubsonic || accounts.currentMusicConnection?.baseURL != before {
            await downloads.activate(accountId: account.id, musicConnection: accounts.currentMusicConnection)
            downloads.useReachability(accounts.currentReachability, accountId: account.id)
        } else if answered {
            // The same address answering again also ends the offline page, which shimmers until it does.
            downloads.useReachability(.reachable, accountId: account.id)
        }
    }
}
