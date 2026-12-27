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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let downloads = DownloadManager.shared
    @State private var addingAccount = false
    /// The account whose server no longer takes its sign-in, while it signs in again.
    @State private var signingIn: Account?
    @State private var addingAddress = false
    @State private var addressToRemove: URL?
    @State private var removeAddressFailed = false
    @State private var editingCustomHeaders = false
    @State private var shownCertificate: ShownCertificate?
    /// The account whose server said that Quick Connect is on, so it can approve the code of another device.
    @State private var quickConnectAccount: UUID?
    @State private var approvingDevice = false

    /// When the server is asked about Quick Connect again.
    private struct QuickConnectCheck: Equatable {
        let source: LibrarySourceID
        let isOffline: Bool
    }

    /// One of the current account's trusted certificates, as it stood when its row was tapped.
    private struct ShownCertificate: Identifiable {
        let accountId: UUID
        let host: String
        let trusted: ServerCertificate
        /// The certificate the server presents instead, when that is neither the trusted one nor one iOS trusts.
        let presented: ServerCertificate?
        var id: String { host }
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
                    }
                    ForEach(insecureHosts, id: \.self) { host in
                        Text(
                            "Connections to \(host) aren't encrypted. Sign in again with https:// once your server supports it."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                    }
                }
                ForEach(accounts.accounts.filter(needsSignIn)) { signInAgain($0) }
                if let current = accounts.currentAccount, !accounts.pendingSignOuts.contains(current.id) {
                    addresses(of: current)
                    SettingsCard {
                        customHeadersRow(for: current)
                        // Never a Subsonic account: its server has no Quick Connect to ask about.
                        if quickConnectAccount == current.id, !OfflinePages.isOffline(accounts: accounts) {
                            SettingsDivider()
                            approveDeviceRow
                        }
                    }
                    serverCertificateRows(for: current)
                }
                SettingsCard {
                    Button {
                        addingAccount = true
                    } label: {
                        SettingsValueRow(title: String(localized: "Add Account"), value: "", symbol: "plus")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add Account")
                    if let current = accounts.currentAccount, !accounts.pendingSignOuts.contains(current.id) {
                        SettingsDivider()
                        SettingsDestructiveRow(
                            title: String(localized: "Sign Out of \(current.userName)"),
                            question: String(localized: "Sign out?"),
                            message: signOutMessage(for: current)
                        ) {
                            Task { await accounts.signOut(current.id) }
                        }
                    }
                    ForEach(accounts.accounts.filter { accounts.signOutFailures[$0.id] != nil }) { account in
                        SettingsDivider()
                        destructiveRow(String(localized: "Try Signing Out of \(account.userName) Again")) {
                            signOut.failedAccount = account
                        }
                    }
                }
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
        .alert("Couldn't remove the address", isPresented: $removeAddressFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again in a moment.")
        }
        .sheet(isPresented: $addingAddress) {
            if let account = accounts.currentAccount {
                AddServerAddressSheet(account: account)
            }
        }
        .sheet(isPresented: $editingCustomHeaders) {
            if let account = accounts.currentAccount {
                CustomHeadersEditor(headers: accounts.customHeaders(for: account.id)) { headers in
                    try await accounts.setCustomHeaders(headers, for: account.id)
                }
            }
        }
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
        .sheet(item: $shownCertificate) { shown in
            CertificateSheet(
                host: shown.host, certificate: shown.presented ?? shown.trusted,
                purpose: shown.presented == nil ? .trusted : .changed
            ) {
                var certificates = accounts.trustedCertificates(for: shown.accountId)
                if let presented = shown.presented {
                    certificates.trust(presented, forHost: shown.host)
                } else {
                    certificates.stopTrusting(host: shown.host)
                }
                try await accounts.setTrustedCertificates(certificates, for: shown.accountId)
            }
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

    private func remove(_ address: URL) {
        guard let account = accounts.currentAccount else { return }
        Task {
            do {
                try await accounts.removeAddress(address, from: account.id)
            } catch {
                // Only saving on this device can fail; the address stays and is still tried.
                removeAddressFailed = true
            }
        }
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

    private var inUseLabel: some View {
        Text("In use")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(SongbirdColor.accent)
    }

    /// Every address the current account's server answers at; Songbird uses whichever answers first.
    private func addresses(of account: Account) -> some View {
        SettingsSection(
            title: String(localized: "Server addresses"),
            footer: String(localized: "Songbird uses whichever address answers first.")
        ) {
            ForEach(Array(account.addresses.enumerated()), id: \.element) { index, address in
                if index > 0 { SettingsDivider() }
                let isInUse = accounts.activeAddress[account.id] == address
                let row = HStack(spacing: 12) {
                    SettingsSymbol(name: address.isPrivateNetworkAddress ? "house" : "globe")
                    VStack(alignment: .leading, spacing: 1) {
                        SettingsRowText(text: Self.label(for: address))
                        Text(address.isPrivateNetworkAddress ? "Home network" : "Anywhere")
                            .font(.footnote)
                            .foregroundStyle(Color.white.dimmed(0.6))
                        // Beside the address, large text left it so little room that its numbers broke apart.
                        if isInUse, dynamicTypeSize.isAccessibilitySize { inUseLabel }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if isInUse, !dynamicTypeSize.isAccessibilitySize { inUseLabel }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(minHeight: 52)
                .contentShape(.rect)
                Group {
                    if account.addresses.count > 1 {
                        Button {
                            addressToRemove = address
                        } label: {
                            row
                        }
                        .buttonStyle(.plain)
                        // At its own row: asked by the whole page, an iPad pointed at the page's edge.
                        .confirmationDialog(
                            "Remove this address?",
                            isPresented: Binding(
                                get: { addressToRemove == address }, set: { if !$0 { addressToRemove = nil } })
                        ) {
                            Button("Remove \(Self.label(for: address))", role: .destructive) { remove(address) }
                        } message: {
                            Text("Songbird stops trying this address. You can add it again later.")
                        }
                    } else {
                        // The last address always stays, so it offers nothing to remove.
                        row.accessibilityElement(children: .ignore)
                            .accessibilityAddTraits(.isStaticText)
                    }
                }
                .accessibilityLabel(
                    [
                        Self.label(for: address),
                        address.isPrivateNetworkAddress
                            ? String(localized: "Home network") : String(localized: "Anywhere"),
                        isInUse ? String(localized: "in use") : nil,
                    ].compactMap { $0 }.joined(separator: ", ")
                )
                .accessibilityHint(account.addresses.count < 2 ? "" : String(localized: "Remove this address"))
            }
            SettingsDivider()
            Button {
                addingAddress = true
            } label: {
                SettingsValueRow(title: String(localized: "Add Address"), value: "", symbol: "plus")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add server address")
        }
    }

    /// The headers a protected address asks for, such as Cloudflare Access service tokens: how many the account
    /// sends, and the way to change them. Their values stay in the Keychain and are only shown in the editor.
    private func customHeadersRow(for account: Account) -> some View {
        let count = accounts.customHeaders(for: account.id).count
        return Button {
            editingCustomHeaders = true
        } label: {
            SettingsValueRow(
                title: String(localized: "Custom Headers"),
                value: count == 0 ? String(localized: "None") : count.formatted(),
                showsDisclosure: true
            )
        }
        .buttonStyle(.plain)
    }

    private var approveDeviceRow: some View {
        Button {
            approvingDevice = true
        } label: {
            SettingsValueRow(
                title: String(localized: "Approve Another Device"), value: String(localized: "Quick Connect"),
                showsDisclosure: true)
        }
        .buttonStyle(.plain)
    }

    /// Asks the current account's server whether Quick Connect is on. A server that has it off, or that can't be
    /// asked, leaves the page without the row.
    private func checkQuickConnect() async {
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

    /// The certificate the listener chose to trust for the account's server, where iOS doesn't trust it by itself
    /// (self-signed, or signed by a private authority): "Trusted", or "Changed" once the server presents another
    /// one that iOS doesn't trust either. An account that needed no such trust has no row. There is one row for
    /// each of the account's hosts with such a certificate, named by its host when there are several.
    @ViewBuilder
    private func serverCertificateRows(for account: Account) -> some View {
        let certificates = accounts.trustedCertificates(for: account.id)
        if !certificates.isEmpty {
            SettingsCard {
                ForEach(Array(certificates.hosts.enumerated()), id: \.element) { index, host in
                    if index > 0 { SettingsDivider() }
                    if let trusted = certificates.certificate(forHost: host) {
                        let presented = ServerTrust.shared.untrustedCertificate(forHost: host)
                            .flatMap { $0.fingerprint == trusted.fingerprint ? nil : $0 }
                        let state = presented == nil ? String(localized: "Trusted") : String(localized: "Changed")
                        Button {
                            shownCertificate = ShownCertificate(
                                accountId: account.id, host: host, trusted: trusted, presented: presented
                            )
                        } label: {
                            SettingsValueRow(
                                title: String(localized: "Server Certificate"),
                                value: certificates.hosts.count > 1 ? "\(host) · \(state)" : state,
                                showsDisclosure: true
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// An address as people write it: scheme, host and port, without a trailing slash.
    static func label(for address: URL) -> String {
        var text = address.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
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
                            .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }
            if isSigningOut {
                Text("Signing out…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isCurrent {
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .foregroundStyle(SongbirdColor.accent)
                    .accessibilityLabel("Current account")
            }
        }
    }

    private var addressDescription: String {
        [account.displayAddress, productName].compactMap { $0 }.joined(separator: " · ")
    }

    private var avatar: some View {
        InitialAvatar(
            name: account.userName, imageURL: imageURL, size: 40,
            color: isCurrent ? SongbirdColor.accent : .gray)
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

private struct AddAddressSheetShape: ViewModifier {
    func body(content: Content) -> some View {
        if ThisDevice.isPad {
            content.padSheetShape(.fitted(about: 220))
        } else {
            content.presentationDetents([.medium])
        }
    }
}

/// Adds another address for the current account's server, checked before it's saved.
private struct AddServerAddressSheet: View {
    let account: Account
    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var isChecking = false
    @State private var failure: String?
    /// The first look at a home address makes iOS ask about the local network, and turns the look away while its
    /// question is still on screen: it is made again when the app is active once more.
    @State private var checksAgainWhenActive = false
    @State private var activations = 0
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address", text: $input, prompt: Text(verbatim: "http://192.168.1.20:\(usualPort)"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($isFocused)
                        .onSubmit(add)
                        .disabled(isChecking)
                        .onChange(of: input) {
                            failure = nil
                            checksAgainWhenActive = false
                        }
                } footer: {
                    if let failure {
                        Text(failure)
                            .foregroundStyle(.red)
                    } else if isChecking {
                        Text("Checking that this address reaches \(account.serverName)…")
                    } else {
                        Text(
                            "Another address for this server, such as your home network address."
                        )
                    }
                }
            }
            .navigationTitle("Add Address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isChecking {
                        LoadingDots(size: .small)
                            .accessibilityLabel("Checking address")
                    } else {
                        Button("Add", action: add)
                            .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .reportsSheetHeight()
            .onAppear { isFocused = true }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                activations += 1
                if checksAgainWhenActive { add() }
            }
        }
        .tint(SongbirdColor.accent)
        .modifier(AddAddressSheetShape())
    }

    /// The port the account's kind of server listens on unless told otherwise, for the example.
    private var usualPort: String { accounts.serverKind(for: account.id) == .subsonic ? "4533" : "8096" }

    private func add() {
        guard !isChecking, !input.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isChecking = true
        failure = nil
        checksAgainWhenActive = false
        let activationsBefore = activations
        Task {
            do {
                try await accounts.addAddress(input, to: account.id)
                dismiss()
            } catch {
                if ServerProbe.candidates(for: input).contains(where: \.isPrivateNetworkAddress) {
                    guard activations == activationsBefore else {
                        isChecking = false
                        return add()
                    }
                    checksAgainWhenActive = true
                }
                let message = error.localizedDescription
                failure = message
                UIAccessibility.post(notification: .announcement, argument: message)
                isChecking = false
            }
        }
    }
}
