import Foundation
import Observation
import ServerKit
import SwiftUI

/// Which accounts' servers have Quick Connect turned on, as each said last. It is kept between launches: a page that
/// offers it has it from its first moment, and nothing on it moves when the server says the same again.
@MainActor
@Observable
final class QuickConnectOffer {
    static let shared = QuickConnectOffer()

    private static let key = "accounts.quickConnect"
    private var offered: Set<UUID>
    @ObservationIgnored private let defaults: UserDefaults
    /// Where the server was asked last, so a button that comes and goes with its page doesn't ask each time.
    @ObservationIgnored private var asked: LibrarySourceID?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        offered = Set((defaults.stringArray(forKey: Self.key) ?? []).compactMap(UUID.init))
    }

    func isMade(to account: UUID?) -> Bool {
        guard let account else { return false }
        #if DEBUG
        // Shows it for the demo library, whose server has no Quick Connect.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugQuickConnect") { return true }
        #endif
        return offered.contains(account)
    }

    func note(_ isOn: Bool, for account: UUID) {
        guard offered.contains(account) != isOn else { return }
        if isOn { offered.insert(account) } else { offered.remove(account) }
        defaults.set(offered.map(\.uuidString).sorted(), forKey: Self.key)
    }

    /// Asks the current account's server. One that can't be asked leaves everything as it was.
    fileprivate func ask(_ accounts: AccountManager, again: Bool, animation: Animation?) async {
        let source = accounts.currentLibrarySource
        // A Subsonic account has no Jellyfin connection, and its server no Quick Connect.
        guard again || asked != source, !OfflinePages.isOffline(accounts: accounts),
            let account = accounts.currentAccountId, let connection = accounts.currentConnection
        else { return }
        asked = source
        guard let isOn = try? await QuickConnectApproval(connection: connection).isEnabled() else {
            if asked == source { asked = nil }
            return
        }
        withAnimation(animation) { note(isOn, for: account) }
    }
}

private struct QuickConnectQuestion: ViewModifier {
    let again: Bool
    @Environment(AccountManager.self) private var accounts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// When the server is asked again.
    private struct Moment: Equatable {
        let source: LibrarySourceID
        let isOffline: Bool
    }

    func body(content: Content) -> some View {
        content.task(
            id: Moment(source: accounts.currentLibrarySource, isOffline: OfflinePages.isOffline(accounts: accounts))
        ) {
            await QuickConnectOffer.shared.ask(accounts, again: again, animation: reduceMotion ? nil : .smooth)
        }
    }
}

/// The page that approves another device's code, for the account in use.
private struct DeviceApproval: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(AccountManager.self) private var accounts

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            if let account = accounts.currentAccount {
                ApproveDeviceSheet(userName: account.userName) { try await approve($0, for: account.id) }
                    // A plain button that opens it would take the glass off the page's own.
                    .buttonStyle(.automatic)
            }
        }
    }

    private func approve(_ code: String, for account: UUID) async throws {
        // Taken now: the server may answer at another of its addresses than when the page opened.
        guard let connection = accounts.connection(for: account) else { throw QuickConnectApprovalError.unreachable }
        do {
            try await QuickConnectApproval(connection: connection).approve(code)
        } catch QuickConnectApprovalError.turnedOff {
            QuickConnectOffer.shared.note(false, for: account)
            throw QuickConnectApprovalError.turnedOff
        }
    }
}

extension View {
    /// Keeps `QuickConnectOffer` up to date for the account in use: once at each of its addresses, or with `again`
    /// every time the view appears.
    func asksAboutQuickConnect(again: Bool = false) -> some View { modifier(QuickConnectQuestion(again: again)) }

    func approvesDevices(isPresented: Binding<Bool>) -> some View { modifier(DeviceApproval(isPresented: isPresented)) }
}
