import DesignSystem
import Observation
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// Every account on this device, pushed from the You sheet's account card: switch, add, sign out.
struct AccountsView: View {
    /// Closes the whole sheet; `dismiss` here would only go back to Settings.
    let close: @MainActor () -> Void
    @Environment(AccountManager.self) private var accounts
    @Environment(SignOutPresentation.self) private var signOut
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let downloads = DownloadManager.shared
    @State private var addingAccount = false
    /// The account whose server no longer takes its sign-in, while it signs in again.
    @State private var signingIn: Account?
    /// The account whose server said that Quick Connect is on, so it can approve the code of another device.
    @State private var quickConnectAccount: UUID?
    @State private var approvingDevice = false

    /// When the server is asked about Quick Connect again.
    private struct QuickConnectCheck: Equatable {
        let source: LibrarySourceID
        let isOffline: Bool
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BrowseContentTitle(title: String(localized: "Accounts"))
                VStack(alignment: .leading, spacing: 6) {
                    SettingsCard {
                        ForEach(Array(accounts.accounts.enumerated()), id: \.element.id) { index, account in
                            if index > 0 { SettingsDivider() }
                            accountButton(account)
                        }
                        SettingsDivider()
                        addAccountButton
                    }
                    ForEach(insecureHosts, id: \.self) { host in
                        Text(
                            "Connections to \(host) aren't encrypted. Sign in again with https:// once your server supports it."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                    }
                }
                ForEach(accounts.accounts.filter(needsSignIn)) { signInAgain($0) }
                if let current = signedInAccount {
                    SettingsCard {
                        // Never a Subsonic account: its server has no Quick Connect to ask about.
                        if quickConnectAccount == current.id, !OfflinePages.isOffline(accounts: accounts) {
                            approveDeviceRow
                            SettingsDivider()
                        }
                        serverRow(for: current)
                    }
                }
                signOutRows
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .padReadingWidth()
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Accounts")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
        .sheet(isPresented: $approvingDevice) {
            if let account = accounts.currentAccount {
                ApproveDeviceSheet(userName: account.userName) { try await approveDevice($0, for: account.id) }
            }
        }
        .task(
            id: QuickConnectCheck(
                source: accounts.currentLibrarySource, isOffline: OfflinePages.isOffline(accounts: accounts))
        ) {
            await checkQuickConnect()
        }
        // One address and one name don't need an iPad's whole screen, so there it is a sheet like the others.
        .fullScreenCover(isPresented: ThisDevice.isPad ? .constant(false) : $addingAccount) { addAccount }
        .sheet(isPresented: ThisDevice.isPad ? $addingAccount : .constant(false)) {
            addAccount
                .padSheetShape(.form)
                // What was typed isn't lost to a stray swipe; Cancel closes it.
                .interactiveDismissDisabled()
        }
        .fullScreenCover(item: $signingIn) { account in
            OnboardingFlow(startsWithIntro: false, signingInAgain: account, onCancel: { signingIn = nil }) {
                signingIn = nil
                close()
            }
        }
        #if DEBUG
        .task { UITestRouteSession.shared.loaded("accounts") }
        #endif
    }

    /// The account in use, unless it is on its way out.
    private var signedInAccount: Account? {
        accounts.currentAccount.flatMap { accounts.pendingSignOuts.contains($0.id) ? nil : $0 }
    }

    private func needsSignIn(_ account: Account) -> Bool {
        #if DEBUG
        // Shows the row without a server that ends the session.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSignInExpired") { return true }
        #endif
        return accounts.issues[account.id] == .signInExpired && !accounts.pendingSignOuts.contains(account.id)
    }

    /// The alert that says so comes once. After "Not Now" this is the way back in that keeps the account's downloads.
    private func signInAgain(_ account: Account) -> some View {
        SettingsSection(footer: AccountIssue.signInExpired.message) {
            Button {
                signingIn = account
            } label: {
                SettingsValueRow(
                    title: String(localized: "Sign In Again"), value: account.userName,
                    showsDisclosure: true, symbol: "person.crop.circle.badge.exclamationmark")
            }
            .buttonStyle(.plain)
        }
    }

    private var addAccount: some View {
        OnboardingFlow(startsWithIntro: false, onCancel: { addingAccount = false }) {
            addingAccount = false
            close()
        }
    }

    /// Signing out deletes what was downloaded with the account, which can be gigabytes.
    private func signOutMessage(for account: Account) -> String {
        let bytes = downloads.accountId == account.id ? downloads.storage.accountBytes : 0
        guard bytes > 0 else { return String(localized: "Songbird forgets this account on this device.") }
        let size = DownloadsSettingsFormatting.bytes(bytes)
        return String(localized: "Songbird forgets this account on this device and deletes its downloads (\(size)).")
    }

    private func accountButton(_ account: Account) -> some View {
        Button {
            // The account is current at once; what follows is the look for its server, which can take many seconds when
            // it can't be reached. The pages behind the sheet show that wait, as they do at launch.
            Task.immediate { await accounts.switchTo(account.id) }
            close()
        } label: {
            AccountRow(
                account: account, isCurrent: account.id == accounts.currentAccountId,
                isSigningOut: accounts.pendingSignOuts.contains(account.id),
                imageURL: accounts.userImageURL(for: account.id),
                productName: accounts.serverKind(for: account.id) == .subsonic
                    ? accounts.detectedServer(for: account.id)?.productName : nil
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(accounts.pendingSignOuts.contains(account.id))
        .accessibilityLabel(
            [
                account.userName, account.displayAddress,
                accounts.detectedServer(for: account.id)?.productName,
                account.isAllstarr ? "allstarr" : nil,
                account.addresses.contains(where: TransportSecurityPolicy.requiresInsecureHTTPApproval)
                    ? String(localized: "Not secure") : nil,
                accounts.pendingSignOuts.contains(account.id)
                    ? String(localized: "signing out")
                    : account.id == accounts.currentAccountId
                        ? String(localized: "current account") : nil,
            ].compactMap { $0 }.joined(separator: ", ")
        )
        .task(id: account.id) { await accounts.loadUserImage(for: account.id) }
    }

    private var addAccountButton: some View {
        Button {
            addingAccount = true
        } label: {
            HStack(spacing: SongbirdSpacing.m) {
                // As wide as the pictures above it, so the words stand in one line.
                SettingsSymbol(name: "plus").frame(width: AccountRow.pictureSize)
                SettingsRowText(text: String(localized: "Add Account"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 52)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add Account")
    }

    private var approveDeviceRow: some View {
        Button {
            approvingDevice = true
        } label: {
            AccountPageRow(
                symbol: QuickConnectSign.symbol, title: String(localized: "Quick Connect"),
                detail: String(localized: "Approve another device"))
        }
        .buttonStyle(.plain)
    }

    private func serverRow(for account: Account) -> some View {
        NavigationLink {
            AccountServerView()
        } label: {
            // Songbird can't connect until the listener has looked at a certificate that changed.
            let needsLook = AccountServerView.hasChangedCertificate(accounts.trustedCertificates(for: account.id))
            AccountPageRow(
                symbol: "server.rack", title: String(localized: "Server"),
                detail: needsLook
                    ? String(localized: "The certificate changed") : String(localized: "Addresses and custom headers"))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var signOutRows: some View {
        let failed = accounts.accounts.filter { accounts.signOutFailures[$0.id] != nil }
        let current = signedInAccount
        if current != nil || !failed.isEmpty {
            SettingsCard {
                if let current {
                    SettingsDestructiveRow(
                        title: String(localized: "Sign Out of \(current.userName)"),
                        question: String(localized: "Sign out?"),
                        message: signOutMessage(for: current)
                    ) {
                        Task { await accounts.signOut(current.id) }
                    }
                }
                ForEach(Array(failed.enumerated()), id: \.element.id) { index, account in
                    if index > 0 || current != nil { SettingsDivider() }
                    destructiveRow(String(localized: "Try Signing Out of \(account.userName) Again")) {
                        signOut.failedAccount = account
                    }
                }
            }
        }
    }

    /// Asks the current account's server whether Quick Connect is on. A server that has it off, or that can't be
    /// asked, leaves the page without the row.
    private func checkQuickConnect() async {
        #if DEBUG
        // Shows the row for the demo library, whose server has no Quick Connect.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugQuickConnect") {
            quickConnectAccount = accounts.currentAccountId
            return
        }
        #endif
        guard !OfflinePages.isOffline(accounts: accounts), let accountId = accounts.currentAccountId,
            let connection = accounts.currentConnection
        else { return }
        let isOn = (try? await QuickConnectApproval(connection: connection).isEnabled()) == true
        guard !Task.isCancelled, accounts.currentAccountId == accountId else { return }
        // The row may join the card now, so it eases in rather than popping.
        withAnimation(reduceMotion ? nil : .smooth) { quickConnectAccount = isOn ? accountId : nil }
    }

    private func approveDevice(_ code: String, for accountId: UUID) async throws {
        // Taken at the tap: the server may answer at another of its addresses than when the sheet opened.
        guard let connection = accounts.connection(for: accountId) else { throw QuickConnectApprovalError.unreachable }
        do {
            try await QuickConnectApproval(connection: connection).approve(code)
        } catch QuickConnectApprovalError.turnedOff {
            quickConnectAccount = nil
            throw QuickConnectApprovalError.turnedOff
        }
    }

    private func destructiveRow(_ title: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(role: .destructive, action: action) {
            SettingsRowText(text: title)
                .foregroundStyle(SongbirdColor.destructiveOnTint)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var insecureHosts: [String] {
        Set(
            accounts.accounts.flatMap(\.addresses)
                .filter(TransportSecurityPolicy.requiresInsecureHTTPApproval)
                .compactMap(TransportSecurityPolicy.host(for:))
        ).sorted()
    }
}

/// Keeps cleanup alerts available after the You sheet closes or onboarding replaces it.
@MainActor
@Observable
final class SignOutPresentation {
    var failedAccount: Account?
    var isShowingAccounts = false
}

struct SignOutFailureAlert: ViewModifier {
    @Environment(AccountManager.self) private var accounts
    @Binding var failedAccount: Account?
    let isEnabled: Bool

    func body(content: Content) -> some View {
        content
            .alert(
                "Couldn't finish signing out",
                isPresented: Binding(
                    get: { isEnabled && failedAccount != nil },
                    set: { if !$0 && isEnabled { failedAccount = nil } }
                ), presenting: failedAccount
            ) { account in
                Button("Try Again") {
                    Task {
                        if !(await accounts.signOut(account.id)) { failedAccount = account }
                    }
                }
                Button("OK", role: .cancel) { failedAccount = nil }
            } message: { account in
                Text(
                    "Songbird couldn't finish signing out of \(account.userName) on \(account.serverName). Try again."
                )
            }
    }
}

private struct AccountRow: View {
    let account: Account
    let isCurrent: Bool
    var isSigningOut = false
    var imageURL: URL? = nil
    var productName: String? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let pictureSize: CGFloat = 40

    var body: some View {
        HStack(spacing: SongbirdSpacing.m) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: SongbirdSpacing.m) {
                    avatar
                    VStack(alignment: .leading, spacing: 4) {
                        AccountNameText(name: account.userName)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(addressDescription)
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        if account.isAllstarr {
                            AllstarrBrandChip()
                        }
                        if account.addresses.contains(where: TransportSecurityPolicy.requiresInsecureHTTPApproval) {
                            InsecureAccountBadge()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                avatar
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.userName)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        Text(addressDescription)
                            .fixedSize(horizontal: false, vertical: true)
                        if account.addresses.contains(where: TransportSecurityPolicy.requiresInsecureHTTPApproval) {
                            InsecureAccountBadge()
                        }
                        if account.isAllstarr {
                            AllstarrBrandChip().fixedSize()
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                }
                Spacer()
            }
            if isSigningOut {
                Text("Signing out…")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isCurrent {
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    // The page takes the playing song's colors, and the accent color is hard to see on some.
                    .foregroundStyle(.white)
                    .accessibilityLabel("Current account")
            }
        }
    }

    private var addressDescription: String {
        [account.displayAddress, productName].compactMap { $0 }.joined(separator: " · ")
    }

    private var avatar: some View {
        InitialAvatar(
            name: account.userName, imageURL: imageURL, size: Self.pictureSize,
            color: isCurrent ? SongbirdColor.accent : .gray)
    }
}

/// A row of the account pages that opens something: a sign, a name and, under it, what is found there.
struct AccountPageRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: SongbirdSpacing.m) {
            SettingsSymbol(name: symbol).frame(width: AccountRow.pictureSize)
            VStack(alignment: .leading, spacing: 1) {
                SettingsRowText(text: title)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white.dimmed(0.35))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct AccountNameText: UIViewRepresentable {
    let name: String

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let traits = UITraitCollection(
            preferredContentSizeCategory: UIContentSizeCategory(context.environment.dynamicTypeSize)
        )
        // Account names wrap without the system inserting hyphens.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineBreakStrategy = []
        paragraph.hyphenationFactor = 0
        paragraph.usesDefaultHyphenation = false
        // A literal hyphen stays within its word rather than offering a line break.
        let displayName = name.replacingOccurrences(of: "-", with: "-\u{2060}")
        label.attributedText = NSAttributedString(
            string: displayName,
            attributes: [
                .font: UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits),
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraph,
            ])
        label.accessibilityLabel = name
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}

#Preview("Account · Accessibility") {
    List {
        AccountRow(
            account: Account(
                serverId: "preview", serverName: "Music", userId: "family", userName: "allstarr-tester",
                addresses: [URL(string: "https://jfm.example.test")!], isAllstarr: true
            ),
            isCurrent: true
        )
        AccountRow(
            account: Account(
                serverId: "preview-insecure", serverName: "Music", userId: "guest", userName: "Guest Listener",
                addresses: [URL(string: "http://music.example.com")!], isAllstarr: true,
                allowsInsecureHTTP: true, insecureHTTPHosts: ["music.example.com"]
            ),
            isCurrent: false
        )
    }
    .dynamicTypeSize(.accessibility5)
    .preferredColorScheme(.dark)
}

#Preview("Account · Not secure") {
    List {
        AccountRow(
            account: Account(
                serverId: "preview", serverName: "Music", userId: "family", userName: "family",
                addresses: [URL(string: "http://music.example.com")!],
                allowsInsecureHTTP: true, insecureHTTPHosts: ["music.example.com"]
            ),
            isCurrent: true
        )
    }
}
