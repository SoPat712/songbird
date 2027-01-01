import ServerKit
import SwiftUI

/// The account's picture, or the row it is in: a tap opens the account pages. Held, it goes straight to the page that
/// signs in another device, where the server has Quick Connect.
struct AccountButton<Label: View>: View {
    let action: @MainActor () -> Void
    @ViewBuilder let label: Label
    @Environment(AccountManager.self) private var accounts
    @State private var isApproving = false
    @State private var holds = 0
    /// The tap that ends the hold does nothing more.
    @State private var isHeld = false

    private var offersQuickConnect: Bool {
        QuickConnectOffer.shared.isMade(to: accounts.currentAccountId) && !OfflinePages.isOffline(accounts: accounts)
    }

    var body: some View {
        Button {
            if isHeld { isHeld = false } else { action() }
        } label: {
            label
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in hold() },
            including: offersQuickConnect ? .all : .subviews
        )
        .sensoryFeedback(.impact(weight: .medium), trigger: holds)
        .accessibilityLabel("Account, \(accounts.currentAccount?.userName ?? String(localized: "Accounts"))")
        .accessibilityActions {
            if offersQuickConnect { Button("Quick Connect") { isApproving = true } }
        }
        .asksAboutQuickConnect()
        .approvesDevices(isPresented: $isApproving)
        .task(id: accounts.currentAccountId) {
            if let id = accounts.currentAccountId { await accounts.loadUserImage(for: id) }
        }
    }

    private func hold() {
        isHeld = true
        holds += 1
        isApproving = true
    }
}
