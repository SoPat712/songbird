import Casting
import DesignSystem
import Observation
import Persistence
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

@main
struct SongbirdApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var launch: AppLaunchModel
    @State private var deepLinks = DeepLinks()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        OfflineGate.install()
        WebCache.keepOffDisk()
        // Starts watching for iOS's Low Data Mode, so the mode is known before the first song or cover is asked for.
        _ = LowDataModel.shared
        #if DEBUG
        UITestSupport.resetSynchronouslyIfRequested()
        CastDebugProbe.runIfRequested()
        #endif
        PlaybackLeftovers.remove()
        // Before the first page: it names services by what the server last said.
        ServiceNames.shared.restore(
            UserDefaults.standard.dictionary(forKey: "services.names") as? [String: String] ?? [:]
        ) {
            UserDefaults.standard.set($0, forKey: "services.names")
        }
        _launch = State(initialValue: AppLaunchModel())
        TipTransactions.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let session = launch.session {
                    RootView()
                        .environment(session.accounts)
                        .environment(session.player)
                        .environment(\.lyricsKaraokeControls, session.karaokeControls)
                        .environment(session.cast)
                        .environment(session.pins)
                        .environment(deepLinks)
                        .modifier(CastFailureAlert(cast: session.cast))
                        .onChange(of: session.player.currentTrack?.id) { _, _ in
                            session.karaokeControls.songDidChange()
                        }
                        .onChange(of: session.player.remoteDeviceName) { _, _ in
                            session.karaokeControls.playbackDeviceDidChange()
                        }
                        .onChange(of: scenePhase, initial: true) { _, phase in
                            if phase == .active {
                                session.cast.setApplicationActive(true)
                            } else if phase == .background {
                                session.cast.setApplicationActive(false)
                            }
                        }
                        .task {
                            #if DEBUG
                            if UITestSupport.requiresLaunchPreparation { return }
                            #endif
                            await session.accounts.load()
                        }
                } else if launch.loadFailed {
                    ContentUnavailableView {
                        Label("Couldn't open Library", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text("Try opening your saved library again.")
                        #if DEBUG
                        if let error = launch.loadError { Text(error).font(.caption2).foregroundStyle(.secondary) }
                        #endif
                    } actions: {
                        Button("Try Again") { Task { await launch.load() } }
                            .frame(minWidth: 44, minHeight: 44)
                    }
                } else {
                    Color(.systemBackground)
                }
            }
            .tint(.accentColor)
            .environment(\.isPadDevice, UIDevice.current.userInterfaceIdiom == .pad)
            // Left to itself, iOS turns a menu that opens upward upside down: the player's, under the big cover, and
            // every row's in the lower half of a list read from bottom to top.
            .menuOrder(.fixed)
            #if DEBUG
            .background { LaunchOrientationRequest().frame(width: 0, height: 0) }
            #endif
            .task { await launch.load() }
            // Coming back to the app retries a library that couldn't open while it was in the background.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, launch.loadFailed { Task { await launch.load() } }
                launch.session?.player.setInBackground(phase == .background)
                DownloadManager.shared.setInBackground(phase == .background)
                // The system may have emptied Caches while the app was away.
                if phase == .active { Task { await CachedSongsIndex.shared.refresh() } }
            }
            .onOpenURL { deepLinks.open($0) }
        }
        .commands {
            SongbirdCommands(
                player: launch.session?.player, accounts: launch.session?.accounts, deepLinks: deepLinks)
        }
    }
}

@MainActor
@Observable
private final class AppLaunchModel {
    private(set) var session: AppSession?
    private(set) var loadFailed = false
    /// The last opening error, shown under the message in debug builds.
    private(set) var loadError: String?
    @ObservationIgnored private var loading: Task<Void, Never>?
    private static let logger = AppLog("launch")

    init() {
        SongbirdIntentRuntime.shared.prepare { [weak self] in
            await self?.load()
        }
        // At launch, so a request from the Watch can wake Songbird in the background.
        WatchConnection.shared.activate()
    }

    func load() async {
        if let loading {
            await loading.value
            return
        }
        guard session == nil else { return }
        loadFailed = false
        let task = Task {
            defer { loading = nil }
            // Found or compiled alongside the database open, so launch never waits on it.
            async let karaokeModel = KaraokeModelSetup.prepare()
            // Quiet retries cover a database that a just-ended copy of the app or a background task still holds.
            let pauses: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]
            for attempt in 0...pauses.count {
                do {
                    let database = try await Task.detached { try AppDatabase.makeShared() }.value
                    let prepared = AppSession(database: database, model: await karaokeModel)
                    // On screen before the server is asked: on a network that never answers that takes seconds, and
                    // the screen can say so meanwhile. Siri and the Watch still wait for the accounts below.
                    session = prepared
                    #if DEBUG
                    if !UITestSupport.requiresLaunchPreparation {
                        await prepared.accounts.load(waitForCapabilityRefresh: false)
                    }
                    #else
                    await prepared.accounts.load(waitForCapabilityRefresh: false)
                    #endif
                    return
                } catch {
                    Self.logger.error(
                        "Opening the database failed (attempt \(attempt + 1)): \(String(describing: error))"
                    )
                    loadError = String(describing: error)
                    if attempt < pauses.count { try? await Task.sleep(for: pauses[attempt]) }
                }
            }
            loadFailed = true
        }
        loading = task
        await task.value
    }
}

@MainActor
private final class AppSession {
    let accounts: AccountManager
    let player: PlayerController
    let karaokeControls: KaraokeControlsState
    let cast: CastController
    let pins: PinnedPlaylists
    private let widgetWriter: WidgetSnapshotWriter
    private let watch: WatchBridge
    private let playingLyrics: PlayingLyrics
    private let lyricsActivity: LyricsActivityBridge
    private let songWait: BackgroundSongWait
    /// Runs whatever is on screen: the phone, CarPlay alone, or nothing.
    private let reconnector: ServerReconnector
    private let serverWaitDetails: ServerWaitDetails
    /// Cover credentials, downloads and offline state for the current account, whatever woke Songbird.
    private let preparer: SessionPreparer

    init(database: AppDatabase, model: KaraokeModelSetup.Configuration) {
        let identity = ClientIdentity(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            deviceName: UIDevice.current.name,
            deviceId: ClientIdentity.persistentDeviceId()
        )
        let accounts = AccountManager(
            database: database,
            tokens: KeychainTokenStore(),
            identity: identity,
            auth: JellyfinAuthClient(identity: identity)
        )
        self.accounts = accounts
        let player = PlayerController(accounts: accounts, database: database)
        player.nowPlayingArtwork = NowPlayingCovers()
        #if DEBUG
        PlaybackLog.shared.start(player: player)
        PowerLog.start(player: player)
        #endif
        self.player = player
        model.configure(player: player)
        karaokeControls = KaraokeControlsState(
            player: player, modelAvailable: model.modelAvailable, preparationFailed: model.preparationFailed,
            sourceCount: model.sourceCount,
            staysOpen: { UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning }
        )
        let cast = CastController()
        cast.configure(player: player, accounts: accounts)
        self.cast = cast
        let pins = PinnedPlaylists()
        self.pins = pins
        let writer = WidgetSnapshotWriter(accounts: accounts, player: player, pins: pins)
        widgetWriter = writer
        accounts.prepareForSignOut = { [weak writer] accountID in
            guard let writer else { throw PlaybackIntentError.unavailable }
            try await writer.prepareForSignOut(accountID)
            try await ScrobblingManager.shared.signOut(accountID: accountID)
        }
        SongbirdIntentRuntime.shared.configure(accounts: accounts, player: player, pins: pins, writer: writer)
        let playingLyrics = PlayingLyrics(accounts: accounts, player: player)
        self.playingLyrics = playingLyrics
        watch = WatchBridge(accounts: accounts, player: player, pins: pins, lyrics: playingLyrics)
        lyricsActivity = LyricsActivityBridge(accounts: accounts, player: player, lyrics: playingLyrics)
        songWait = BackgroundSongWait(player: player)
        reconnector = ServerReconnector(player: player, accounts: accounts)
        serverWaitDetails = ServerWaitDetails(player: player, accounts: accounts)
        reconnector.start()
        preparer = SessionPreparer(accounts: accounts)
        preparer.start()
    }
}

private struct CastFailureAlert: ViewModifier {
    let cast: CastController

    func body(content: Content) -> some View {
        content.alert(
            cast.failure?.title ?? String(localized: "Couldn't connect"),
            isPresented: Binding(
                get: { cast.failure != nil && !cast.isPickerPresented },
                set: { if !$0 { cast.dismissFailure() } }
            ),
            presenting: cast.failure
        ) { _ in
            Button("OK", role: .cancel) { cast.dismissFailure() }
        } message: { failure in
            Text(failure.message)
        }
    }
}

/// Waits for saved accounts before choosing onboarding or the main app.
struct RootView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var signOut = SignOutPresentation()
    @State private var home = HomeModel()
    @State private var library = LibraryLandingModel()
    @State private var forYou = ForYouModel()
    @State private var isPrepared = false
    @State private var preparedAccountID: UUID?
    @State private var launchSupportsForYou = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var didAttemptSubsonicDemo = false
    @State private var subsonicDemoSignIn: Task<Void, Never>?
    #endif

    var body: some View {
        let account = accounts.currentAccount
        let artworkAuthorization = ArtworkAuthorization.current(accounts)
        Group {
            #if DEBUG
            UITestLaunchGate {
                if let route = UITestSupport.route, route.isOnboarding {
                    OnboardingFlow(debugRoute: route)
                } else if let route = UITestSupport.route, route.isFixture {
                    DebugFixtureScreen(route: route)
                } else {
                    content
                }
            }
            #else
            content
            #endif
        }
        .environment(signOut)
        .onChange(of: artworkAuthorization, initial: true) { _, authorization in
            ArtworkPipeline.shared.authorizer = authorization?.authorizer
        }
        // A downloaded song keeps its cover and its lyrics with it; looked at again whenever the downloads change
        // or the server comes back.
        .onChange(of: DownloadExtras.key(accounts: accounts), initial: true) {
            DownloadExtras.shared.check(accounts: accounts)
        }
        // The Library's lists are saved whole while the server answers, so they are whole offline.
        .onChange(of: OfflineLists.key(accounts: accounts), initial: true) {
            OfflineLists.shared.fill(accounts: accounts)
        }
        .onChange(of: accounts.signOutFailures, initial: true) {
            if let failed = signOut.failedAccount, accounts.signOutFailures[failed.id] == nil {
                signOut.failedAccount = nil
            }
            if signOut.failedAccount == nil {
                signOut.failedAccount = accounts.accounts.first { accounts.signOutFailures[$0.id] != nil }
            }
        }
        .modifier(SignOutFailureAlert(failedAccount: $signOut.failedAccount, isEnabled: !signOut.isShowingAccounts))
    }

    @ViewBuilder
    private var content: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            if accounts.loadFailed
                || (accounts.isLoaded && accounts.currentAccount == nil && !accounts.accounts.isEmpty)
            {
                ContentUnavailableView {
                    Label("Couldn't load accounts", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Try opening your saved accounts again.")
                } actions: {
                    Button("Try Again") { Task { await prepareLaunch() } }
                        .frame(minWidth: 44, minHeight: 44)
                }
            } else if isPrepared, preparedAccountID == accounts.currentAccountId {
                if accounts.accounts.isEmpty {
                    OnboardingFlow(startsWithIntro: true)
                        .transition(.opacity)
                } else if accounts.currentAccount != nil {
                    MainView(home: home, library: library, forYou: forYou, supportsForYou: launchSupportsForYou)
                        .transition(.opacity)
                }
            } else if accounts.isLoaded, accounts.currentAccount != nil {
                ServerWaitNotice().id(accounts.currentAccountId)
            }
        }
        .task(id: launchRequest) { await prepareLaunch() }
    }

    private var launchRequest: RootLaunchRequest {
        RootLaunchRequest(
            accountID: accounts.currentAccountId, accountsLoaded: accounts.isLoaded,
            reachability: accounts.currentReachability, capabilitiesKnown: accounts.currentCapabilitiesKnown
        )
    }

    private func prepareLaunch() async {
        guard !isPrepared || preparedAccountID != accounts.currentAccountId else { return }
        await accounts.load(waitForCapabilityRefresh: false)
        guard !Task.isCancelled else { return }
        #if DEBUG && targetEnvironment(simulator)
        if !didAttemptSubsonicDemo, accounts.isLoaded, accounts.accounts.isEmpty,
            ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSubsonicDemo")
        {
            didAttemptSubsonicDemo = true
            subsonicDemoSignIn = Task { await DebugSubsonicDemo.signIn(accounts: accounts) }
        }
        await subsonicDemoSignIn?.value
        guard !Task.isCancelled else { return }
        #endif
        let destination = AppLaunchGate.destination(
            databaseReady: true, accountsLoaded: accounts.isLoaded, hasAccounts: !accounts.accounts.isEmpty,
            reachability: accounts.currentReachability, capabilitiesKnown: accounts.currentCapabilitiesKnown
        )
        guard destination != .waiting else { return }
        if destination == .main {
            let accountID = accounts.currentAccountId
            let connection = accounts.currentMusicConnection
            let reachability = accounts.currentReachability
            let capabilities = accountID.flatMap { accounts.launchCapabilities[$0] }
            launchSupportsForYou =
                MusicFeatureVisibility(
                    music: accounts.currentMusicCapabilities ?? connection?.capabilities ?? MusicServerCapabilities(),
                    allstarr: capabilities
                ).showsForYou
            await AccountResponseCache.shared.use(accounts)
            await home.prepare(
                musicConnection: connection,
                source: HomeSourceID(
                    accountID: accountID, musicConnection: connection, capabilities: capabilities,
                    musicCapabilities: accounts.currentMusicCapabilities
                ),
                capabilities: capabilities
            )
            guard !Task.isCancelled, accounts.currentAccountId == accountID else { return }
            home.startFirstLoad()
            // Home shows now with its placeholders while the other tabs prepare behind it. Waiting for them here
            // kept a first sign-in on a blank screen: nothing is cached yet, and a reachability or capability
            // update restarted this task, which dropped the wait without ever showing Home.
            Task { [library, forYou] in
                async let libraryPreparation: Void = library.prepare(
                    connection: connection, source: LibrarySourceID(accountID: accountID, musicConnection: connection)
                )
                async let forYouPreparation: Void = forYou.prepare(
                    connection: connection?.jellyfin,
                    source: ForYouSourceID(
                        accountID: accountID, connection: connection?.jellyfin, capabilities: capabilities)
                )
                let downloads = DownloadManager.shared
                async let downloadActivation: Void = downloads.activate(
                    accountId: accountID, musicConnection: connection)
                // Offline rows tell cached songs (which play) from songs that need the server.
                async let cachedActivation: Void = CachedSongsIndex.shared.activate(accountId: accountID)
                await libraryPreparation
                guard accounts.currentAccountId == accountID else { return }
                SiriVocabulary.restore(accountID: accountID, songCount: library.counts.songs)
                _ = await (forYouPreparation, downloadActivation, cachedActivation)
                guard accounts.currentAccountId == accountID else { return }
                if let accountID, downloads.reachability.phase == .unknown {
                    downloads.useReachability(reachability, accountId: accountID)
                }
            }
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
            preparedAccountID = accounts.currentAccountId
            isPrepared = true
        }
    }
}

/// Says what a launch is waiting for once it takes longer than usual, instead of a screen that stays empty.
private struct ServerWaitNotice: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false

    var body: some View {
        VStack(spacing: SongbirdSpacing.l) {
            if isShown {
                LoadingDots().accessibilityHidden(true)
                Text("Looking for your server…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(SongbirdSpacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { isShown = true }
        }
    }
}

private struct RootLaunchRequest: Hashable {
    let accountID: UUID?
    let accountsLoaded: Bool
    let reachability: ServerReachability
    let capabilitiesKnown: Bool
}
