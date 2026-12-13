import SongbirdModels
import CarPlay
import CarPlayContent
import DesignSystem
import Player
import ServerKit
import UIKit

/// The car screen: its root and tabs, rebuilt when the account or its allstarr features change, and the
/// session housekeeping the phone's window does when it's open. CarPlay can start Songbird with no phone window,
/// so everything comes from the intents' headless session, never from a SwiftUI view.
@MainActor
final class CarPlayController: NSObject, CPTabBarTemplateDelegate {
    private struct SessionKey: Equatable {
        let accountID: UUID?
        let address: URL?
        let scope: MusicLibraryScope?
        let authorization: ArtworkAuthorization?
        let reachability: ServerReachability
    }

    private let interface: CPInterfaceController
    private var context: CarPlayContext?
    private var nowPlaying: CarPlayNowPlayingController?
    private var statusTemplate: CPListTemplate?
    private var tabBar: CPTabBarTemplate?
    private var tabs: [CarPlayTab: any CarPlayTabContent] = [:]
    private var shownTabs: [CarPlayTab] = []
    private var accountID: UUID?
    private var preparedSession: (accountID: UUID?, scope: MusicLibraryScope?)?
    private var stateObservation: CarPlayObservation<CarPlayTabState>?
    private var sessionObservation: CarPlayObservation<SessionKey>?
    private var startTask: Task<Void, Never>?

    init(interface: CPInterfaceController) {
        self.interface = interface
        super.init()
    }

    func start() {
        showStatus(String(localized: "Opening Songbird…"), isLoading: true)
        startTask = Task { [weak self] in await self?.connect() }
    }

    func stop() {
        startTask?.cancel()
        stateObservation?.cancel()
        sessionObservation?.cancel()
        nowPlaying?.stop()
        context?.stop()
        tabs = [:]
        tabBar = nil
    }

    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        tabs.values.first { $0.template === selectedTemplate }?.didSelect()
    }

    private func connect() async {
        let runtime = SongbirdIntentRuntime.shared
        while !Task.isCancelled {
            // Opens the database and accounts as Siri and widgets do; a signed-out session still has accounts.
            _ = try? await runtime.ready()
            if let accounts = runtime.accounts, let player = runtime.player, accounts.isLoaded {
                return begin(accounts: accounts, player: player)
            }
            showStatus(
                String(localized: "Open Songbird on your iPhone"),
                subtitle: String(localized: "Songbird couldn't open your library.")
            )
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    private func begin(accounts: AccountManager, player: PlayerController) {
        let context = CarPlayContext(interface: interface, accounts: accounts, player: player)
        self.context = context
        let nowPlaying = CarPlayNowPlayingController(context: context)
        nowPlaying.start()
        self.nowPlaying = nowPlaying
        sessionObservation = CarPlayObservation({
            let connection = accounts.currentMusicConnection
            return SessionKey(
                accountID: accounts.currentAccountId, address: connection?.baseURL, scope: connection?.scope,
                authorization: connection.map {
                    ArtworkAuthorization(serverURL: $0.baseURL, headers: $0.headers, asksWithoutStandIns: $0.isAllstarr)
                },
                reachability: accounts.currentReachability
            )
        }) { [weak self] key in
            self?.prepareSession(key)
        }
        stateObservation = CarPlayObservation({ [unowned context] in
            let accountID = accounts.currentAccountId.flatMap { accounts.pendingSignOuts.contains($0) ? nil : $0 }
            let connection = accounts.currentMusicConnection
            let capabilities = accounts.currentCapabilities
            // The phone's For You gate (MainView): an allstarr account with mixes or followed releases.
            let supportsForYou = accounts.currentServerKind == .allstarr
                && ((accounts.currentMusicCapabilities?.mixes == true && capabilities?.supports(.mixes) == true)
                    || capabilities?.supports(.releases) == true)
            return CarPlayTabState(
                account: CarPlayAccountState(
                    accountID: accountID, supportsForYou: supportsForYou, isOffline: context.isOffline
                ),
                source: LibrarySourceID(accountID: accountID, musicConnection: connection),
                address: connection?.baseURL, capabilities: capabilities,
                musicCapabilities: accounts.currentMusicCapabilities
            )
        }) { [weak self] state in
            self?.apply(state)
        }
    }

    private func apply(_ state: CarPlayTabState) {
        guard let context else { return }
        let wanted = CarPlayLayout.tabs(for: state.account, maximumTabCount: CPTabBarTemplate.maximumTabCount)
        guard !wanted.isEmpty else {
            tabs = [:]
            tabBar = nil
            shownTabs = []
            accountID = nil
            return showStatus(String(localized: "Open Songbird on your iPhone to sign in"))
        }
        if accountID != state.account.accountID {
            // Pages opened for the previous account can't play for this one.
            if accountID != nil { context.popToRoot() }
            accountID = state.account.accountID
        }
        for tab in Array(tabs.keys) where !wanted.contains(tab) { tabs[tab] = nil }
        for tab in wanted {
            let content = tabs[tab] ?? makeTab(tab, context: context)
            tabs[tab] = content
            content.update(state)
        }
        let templates = wanted.compactMap { tabs[$0]?.template }
        if let tabBar {
            if wanted != shownTabs { tabBar.updateTemplates(templates) }
        } else {
            let tabBar = CPTabBarTemplate(templates: templates)
            tabBar.delegate = self
            self.tabBar = tabBar
            statusTemplate = nil
            interface.setRootTemplate(tabBar, animated: false) { _, _ in }
        }
        shownTabs = wanted
    }

    private func makeTab(_ tab: CarPlayTab, context: CarPlayContext) -> any CarPlayTabContent {
        switch tab {
        case .home: CarPlayHomeTab(context: context)
        case .library: CarPlayLibraryTab(context: context)
        case .forYou: CarPlayForYouTab(context: context)
        case .search: CarPlaySearchTab(context: context)
        }
    }

    /// One message in place of the tabs: opening, signed out, or a library that couldn't open.
    private func showStatus(_ title: String, subtitle: String? = nil, isLoading: Bool = false) {
        let template = statusTemplate ?? CPListTemplate(title: String(localized: "Songbird"), sections: [])
        template.emptyViewTitleVariants = [title]
        template.emptyViewSubtitleVariants = subtitle.map { [$0] } ?? []
        template.showsSpinnerWhileEmpty = isLoading
        guard statusTemplate == nil else { return }
        statusTemplate = template
        tabBar = nil
        shownTabs = []
        interface.setRootTemplate(template, animated: false) { _, _ in }
    }

    /// What the phone's RootView does for an account while its window is open: artwork credentials, the
    /// account's response snapshots, and its downloads and offline state.
    private func prepareSession(_ key: SessionKey) {
        if ArtworkPipeline.shared.authorizer != key.authorization { ArtworkPipeline.shared.authorizer = key.authorization }
        guard let accounts = context?.accounts else { return }
        let connection = accounts.currentMusicConnection
        let activates = preparedSession.map { $0.accountID != key.accountID || $0.scope != key.scope } ?? true
        preparedSession = (key.accountID, key.scope)
        Task {
            await AccountResponseCache.shared.use(accounts)
            guard accounts.currentAccountId == key.accountID, accounts.currentMusicConnection?.scope == key.scope else { return }
            let downloads = DownloadManager.shared
            if activates {
                await downloads.activate(accountId: key.accountID, musicConnection: connection)
                // Songs kept from listening play offline too; without this, started by CarPlay alone, only
                // downloads counted as on the phone.
                await CachedSongsIndex.shared.activate(accountId: key.accountID)
            }
            guard let accountID = key.accountID, accounts.currentAccountId == accountID,
                  downloads.reachability.phase == .unknown else { return }
            downloads.useReachability(key.reachability, accountId: accountID)
        }
    }
}
