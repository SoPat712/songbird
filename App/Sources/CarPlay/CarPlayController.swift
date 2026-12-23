import CarPlay
import CarPlayContent
import DesignSystem
import Player
import ServerKit
import SongbirdModels
import UIKit

/// The car screen: its root and tabs, rebuilt when the account or its allstarr features change. CarPlay can start
/// Songbird with no phone window, so everything comes from the intents' headless session, never from a SwiftUI
/// view; the session's own housekeeping is `SessionPreparer`'s.
@MainActor
final class CarPlayController: NSObject, CPTabBarTemplateDelegate {
    private let interface: CPInterfaceController
    private var context: CarPlayContext?
    private var nowPlaying: CarPlayNowPlayingController?
    private var statusTemplate: CPListTemplate?
    private var tabBar: CPTabBarTemplate?
    private var tabs: [CarPlayTab: any CarPlayTabContent] = [:]
    private var shownTabs: [CarPlayTab] = []
    private var accountID: UUID?
    private var wasOffline = false
    private var stateObservation: CarPlayObservation<CarPlayTabState>?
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
        nowPlaying?.stop()
        context?.stop()
        tabs = [:]
        tabBar = nil
    }

    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        context?.tabWasSelected()
        context?.artwork.retryFailed()
        tabs.values.first { $0.template === selectedTemplate }?.didSelect()
    }

    private func connect() async {
        let runtime = SongbirdIntentRuntime.shared
        while !Task.isCancelled {
            // Opens the database and accounts as Siri and widgets do; a signed-out session still has accounts.
            _ = try? await runtime.readyPlayer()
            // In Offline mode there is no server to wait for, and the car sat on "Opening Songbird…" for it.
            if let accounts = runtime.accounts, !OfflinePages.isOffline(accounts: accounts) {
                _ = try? await runtime.ready()
            }
            guard !Task.isCancelled else { return }
            if let accounts = runtime.accounts, let player = runtime.player, accounts.isLoaded {
                return begin(accounts: accounts, player: player)
            }
            showStatus(
                String(localized: "Couldn't open your library"), subtitle: String(localized: "Trying again…")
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
        stateObservation = CarPlayObservation({ [unowned context] in
            let accountID = accounts.currentAccountId.flatMap { accounts.pendingSignOuts.contains($0) ? nil : $0 }
            let connection = accounts.currentMusicConnection
            let capabilities = accounts.currentCapabilities
            // CarPlay's For You has mixes and followed releases only; the phone's also shows stats and taste, so a
            // server with only those has the tab on the phone and not in the car.
            let supportsForYou =
                accounts.currentServerKind == .allstarr
                && ((accounts.currentMusicCapabilities?.mixes == true && capabilities?.supports(.mixes) == true)
                    || capabilities?.supports(.releases) == true)
            return CarPlayTabState(
                account: CarPlayAccountState(
                    accountID: accountID, supportsForYou: supportsForYou, isOffline: context.isOffline
                ),
                source: LibrarySourceID(accountID: accountID, musicConnection: connection),
                address: connection?.baseURL, capabilities: capabilities,
                musicCapabilities: accounts.currentMusicCapabilities, issue: accounts.currentIssue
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
            // Apple's CarPlay rules allow naming the problem but not asking the driver to pick up the iPhone.
            return showStatus(
                String(localized: "You're not signed in"),
                subtitle: String(localized: "Songbird plays from your own music server."))
        }
        if accountID != state.account.accountID {
            // Pages opened for the previous account can't play for this one.
            if accountID != nil { context.popToRoot() }
            accountID = state.account.accountID
        }
        if wasOffline, !state.account.isOffline { context.artwork.retryFailed() }
        wasOffline = state.account.isOffline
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
}
