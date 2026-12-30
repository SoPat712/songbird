import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The server of the account in use, a page of its own under the accounts: the addresses it answers at, the headers a
/// protected address asks for, and the certificates the listener chose to trust.
struct AccountServerView: View {
    @Environment(AccountManager.self) private var accounts
    @State private var addingAddress = false
    @State private var addressToRemove: URL?
    @State private var removeAddressFailed = false
    @State private var editingCustomHeaders = false
    @State private var shownCertificate: ShownCertificate?

    /// One of the account's trusted certificates, as it stood when its row was tapped.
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
                BrowseContentTitle(title: String(localized: "Server"))
                if let account = accounts.currentAccount {
                    addresses(of: account)
                    SettingsCard { customHeadersRow(for: account) }
                    certificates(of: account)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .padReadingWidth()
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Server")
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
    }

    // MARK: Addresses

    /// Every address the server answers at; Songbird uses whichever answers first.
    private func addresses(of account: Account) -> some View {
        SettingsSection(
            title: String(localized: "Server addresses"),
            footer: String(localized: "Songbird uses whichever address answers first.")
        ) {
            ForEach(Array(account.addresses.enumerated()), id: \.element) { index, address in
                if index > 0 { SettingsDivider() }
                // With one address there is nothing to tell apart.
                let isInUse = account.addresses.count > 1 && accounts.activeAddress[account.id] == address
                addressRow(address, isInUse: isInUse, mayGo: account.addresses.count > 1)
                    .accessibilityLabel(
                        [
                            Self.label(for: address), Self.reach(of: address),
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

    @ViewBuilder
    private func addressRow(_ address: URL, isInUse: Bool, mayGo: Bool) -> some View {
        let row = HStack(spacing: 12) {
            SettingsSymbol(name: address.isPrivateNetworkAddress ? "house" : "globe")
            VStack(alignment: .leading, spacing: 1) {
                SettingsRowText(text: Self.shortLabel(for: address))
                Text(Self.reach(of: address))
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isInUse {
                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 52)
        .contentShape(.rect)
        if mayGo {
            Button {
                addressToRemove = address
            } label: {
                row
            }
            .buttonStyle(.plain)
            // At its own row: asked by the whole page, an iPad pointed at the page's edge.
            .confirmationDialog(
                "Remove this address?",
                isPresented: Binding(get: { addressToRemove == address }, set: { if !$0 { addressToRemove = nil } })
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

    private static func reach(of address: URL) -> String {
        address.isPrivateNetworkAddress ? String(localized: "Home network") : String(localized: "Anywhere")
    }

    /// An address as people write it: scheme, host and port, without a trailing slash.
    private static func label(for address: URL) -> String {
        var text = address.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// The same without the scheme every address should have; one that isn't encrypted keeps its own.
    private static func shortLabel(for address: URL) -> String {
        let text = label(for: address)
        return text.lowercased().hasPrefix("https://") ? String(text.dropFirst(8)) : text
    }

    // MARK: Headers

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

    // MARK: Certificates

    /// Whether a server now presents another certificate than the trusted one, which iOS doesn't trust either.
    static func hasChangedCertificate(_ certificates: ServerTrustPins) -> Bool {
        certificates.hosts.contains { host in
            certificates.certificate(forHost: host).flatMap { presented(insteadOf: $0, host: host) } != nil
        }
    }

    private static func presented(insteadOf trusted: ServerCertificate, host: String) -> ServerCertificate? {
        ServerTrust.shared.untrustedCertificate(forHost: host)
            .flatMap { $0.fingerprint == trusted.fingerprint ? nil : $0 }
    }

    /// The certificate the listener chose to trust for the account's server, where iOS doesn't trust it by itself
    /// (self-signed, or signed by a private authority): "Trusted", or "Changed" once the server presents another
    /// one that iOS doesn't trust either. An account that needed no such trust has no row. There is one row for
    /// each of the account's hosts with such a certificate, named by its host when there are several.
    @ViewBuilder
    private func certificates(of account: Account) -> some View {
        let certificates = accounts.trustedCertificates(for: account.id)
        if !certificates.isEmpty {
            SettingsCard {
                ForEach(Array(certificates.hosts.enumerated()), id: \.element) { index, host in
                    if index > 0 { SettingsDivider() }
                    if let trusted = certificates.certificate(forHost: host) {
                        let presented = Self.presented(insteadOf: trusted, host: host)
                        let state = presented == nil ? String(localized: "Trusted") : String(localized: "Changed")
                        Button {
                            shownCertificate = ShownCertificate(
                                accountId: account.id, host: host, trusted: trusted, presented: presented)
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
                        Button(action: add) { BarButtonLabel("Add") }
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

private struct AddAddressSheetShape: ViewModifier {
    func body(content: Content) -> some View {
        if ThisDevice.isPad {
            content.padSheetShape(.fitted(about: 220))
        } else {
            content.presentationDetents([.medium])
        }
    }
}
