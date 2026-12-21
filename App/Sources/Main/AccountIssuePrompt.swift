import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// Says that the account can't be used although its server answers, once for each account and reason, and opens
/// sign-in for the same server when that is the way out. The pages themselves could only blame the connection.
struct AccountIssuePrompt: ViewModifier {
    private struct Shown: Equatable {
        let accountID: UUID
        let issue: AccountIssue
    }

    /// Another prompt or the player is up, and two can't show at once.
    let isBlocked: Bool

    @Environment(AccountManager.self) private var accounts
    @State private var shown: Shown?
    @State private var told: Shown?
    @State private var signingIn: Account?

    private var current: Shown? {
        guard let id = accounts.currentAccountId, let issue = accounts.currentIssue else { return nil }
        return Shown(accountID: id, issue: issue)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: current, initial: true) { update() }
            .onChange(of: isBlocked) { update() }
            .alert(
                shown?.issue == .signInExpired
                    ? String(localized: "You're signed out") : String(localized: "Your server needs an update"),
                isPresented: Binding(get: { shown != nil }, set: { if !$0 { shown = nil } }),
                presenting: shown
            ) { shown in
                if shown.issue == .signInExpired {
                    Button("Sign In Again") { signingIn = accounts.accounts.first { $0.id == shown.accountID } }
                    Button("Not Now", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { shown in
                Text(shown.issue.message)
            }
            .fullScreenCover(item: $signingIn) { account in
                OnboardingFlow(startsWithIntro: false, signingInAgain: account, onCancel: { signingIn = nil }) {
                    signingIn = nil
                }
            }
    }

    private func update() {
        guard let current else {
            // Signed in again, or the server was updated: the same trouble later is news.
            told = nil
            shown = nil
            return
        }
        guard !isBlocked, current != told else { return }
        told = current
        shown = current
    }
}
