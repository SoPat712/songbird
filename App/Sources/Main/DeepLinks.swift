import Foundation
import Observation
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Tab identities used when a widget opens a browsing destination.
enum BrowseTab: Hashable {
    case home, library, forYou, search
}

/// Retains incoming links through cold launch and onboarding until the tabs can consume them.
@MainActor
@Observable
final class DeepLinks {
    struct Request: Equatable {
        let id = UUID()
        let destination: Destination
        let accountID: UUID?
    }

    enum Destination: Equatable {
        case nowPlaying
        case album(String)
        case playlist(String)
        /// From the iPad menu bar.
        case tab(BrowseTab)
    }

    private(set) var pending: Request?

    func open(_ url: URL) {
        guard url.scheme?.lowercased() == "songbird", url.user == nil, url.password == nil,
            url.port == nil, url.fragment == nil,
            let link = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return }
        let query = link.queryItems ?? []
        guard
            query.isEmpty
                || (query.count == 1 && query[0].name == "account"
                    && query[0].value.flatMap(UUID.init(uuidString:)) != nil)
        else { return }
        let accountID = query.first?.value.flatMap(UUID.init(uuidString:))
        let components = url.pathComponents.filter { $0 != "/" }
        switch url.host?.lowercased() {
        case "nowplaying" where components.isEmpty:
            pending = Request(destination: .nowPlaying, accountID: accountID)
        case "album" where components.count == 1:
            guard let id = components.first, validID(id), let accountID else { return }
            pending = Request(destination: .album(id), accountID: accountID)
        case "playlist" where components.count == 1:
            guard let id = components.first, validID(id), let accountID else { return }
            pending = Request(destination: .playlist(id), accountID: accountID)
        default: break
        }
    }

    /// Opens a destination for the current account, as the menu bar's Go items do.
    func go(to destination: Destination) {
        pending = Request(destination: destination, accountID: nil)
    }

    func consume(_ request: Request) {
        if pending?.id == request.id { pending = nil }
    }

    private func validID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 512 && value != "." && value != ".."
            && !value.contains("/") && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

extension View {
    /// Connects incoming widget links to the existing tab stacks and Now Playing presentation.
    func widgetDeepLinks(
        home: BrowseRouter, library: BrowseRouter, search: BrowseRouter,
        selectedTab: Binding<BrowseTab>, showsNowPlaying: Binding<Bool>, showsYou: Binding<Bool>
    ) -> some View {
        modifier(
            WidgetDeepLinkModifier(
                home: home, library: library, search: search,
                selectedTab: selectedTab, showsNowPlaying: showsNowPlaying, showsYou: showsYou))
    }
}

private struct WidgetDeepLinkModifier: ViewModifier {
    let home: BrowseRouter
    let library: BrowseRouter
    let search: BrowseRouter
    @Binding var selectedTab: BrowseTab
    @Binding var showsNowPlaying: Bool
    @Binding var showsYou: Bool
    @Environment(DeepLinks.self) private var links
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player

    func body(content: Content) -> some View {
        content
            .onChange(of: links.pending, initial: true) { route() }
            .onChange(of: accounts.currentAccountId) { route() }
            .onChange(of: player.currentTrack?.id) { route() }
    }

    private func route() {
        guard let request = links.pending, accounts.currentAccountId != nil else { return }
        if let accountID = request.accountID, accountID != accounts.currentAccountId {
            links.consume(request)
            return
        }
        switch request.destination {
        case .nowPlaying:
            guard player.currentTrack != nil else { return }
            showsNowPlaying = true
        case .album(let id):
            showsNowPlaying = false
            activeRouter.show(AlbumSummary(id: id, title: "", artist: ""))
        case .playlist(let id):
            showsNowPlaying = false
            activeRouter.show(PlaylistSummary(id: id, name: "", songCount: 0, duration: 0))
        case .tab(let tab):
            showsNowPlaying = false
            selectedTab = tab
        }
        // The player can't come up over the account sheet, and a page opens behind it: the tap seemed to do nothing
        // until that sheet was closed.
        showsYou = false
        links.consume(request)
    }

    private var activeRouter: BrowseRouter {
        switch selectedTab {
        case .home: return home
        case .library: return library
        case .search: return search
        case .forYou:
            // For You has no browsing stack; links open on Home.
            selectedTab = .home
            return home
        }
    }
}
