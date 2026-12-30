import DesignSystem
import Player
import ServerKit
import SwiftUI

struct ScrobblingView: View {
    @Environment(AccountManager.self) private var accounts
    @State private var scrobbling = ScrobblingManager.shared
    @State private var showsListenBrainz = false
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        ScrobblingContent(
            connections: accounts.currentAccountId.flatMap { scrobbling.connections[$0] } ?? [:],
            refused: accounts.currentAccountId.flatMap { scrobbling.refusedSignIns[$0] } ?? [],
            isBusy: busy || accounts.currentAccountId == nil,
            connect: connect,
            disconnect: disconnect
        )
        .task(id: accounts.currentAccountId) {
            guard let id = accounts.currentAccountId else { return }
            do { try await scrobbling.load(accountID: id) } catch { errorMessage = error.localizedDescription }
            #if DEBUG
            UITestRouteSession.shared.loaded("settings-scrobbling")
            #endif
        }
        .sheet(isPresented: $showsListenBrainz) {
            if let accountID = accounts.currentAccountId {
                ListenBrainzConnectionView(accountID: accountID)
                    .id(accountID)
            }
        }
        .onChange(of: accounts.currentAccountId) {
            showsListenBrainz = false
        }
        .alert(
            "Couldn't update scrobbling",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? String(localized: "Try again."))
        }
    }

    private func connect(_ service: ScrobblingService) {
        guard accounts.currentAccountId != nil else { return }
        switch service {
        case .listenBrainz: showsListenBrainz = true
        }
    }

    private func disconnect(_ service: ScrobblingService) {
        guard let accountID = accounts.currentAccountId else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await scrobbling.disconnect(service, accountID: accountID) } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct ScrobblingContent: View {
    let connections: [ScrobblingService: String]
    /// Connected services that no longer take the saved sign-in.
    var refused: Set<ScrobblingService> = []
    let isBusy: Bool
    let connect: (ScrobblingService) -> Void
    let disconnect: (ScrobblingService) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                BrowseContentTitle(title: String(localized: "Scrobbling"))
                SettingsCard {
                    ForEach(ScrobblingService.allCases) { service in
                        serviceRow(service)
                        if refused.contains(service) {
                            SettingsDivider()
                            Button("Disconnect") { disconnect(service) }
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                                .padding(.horizontal, 14)
                                .accessibilityLabel("Disconnect from \(service.name)")
                                .disabled(isBusy)
                                .transition(.opacity)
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
        .navigationTitle("Scrobbling")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private func serviceRow(_ service: ScrobblingService) -> some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                SettingsRowText(text: service.name)
                if let username = connections[service] {
                    Text(
                        refused.contains(service)
                            ? String(
                                localized:
                                    "\(service.name) no longer accepts this sign-in. Connect again to send the songs that are waiting."
                            )
                            : String(localized: "Connected as \(username)")
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                }
            }
            // Room above and below once the words take more lines than the button is tall.
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                if connections[service] == nil || refused.contains(service) {
                    connect(service)
                } else {
                    disconnect(service)
                }
            } label: {
                // The room to tap belongs to the button's label; around the button, only the word took the tap.
                Text(buttonTitle(service))
                    .font(.subheadline)
                    .contentTransition(.opacity)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel(
                connections[service] == nil || refused.contains(service)
                    ? String(localized: "Connect to \(service.name)")
                    : String(localized: "Disconnect from \(service.name)")
            )
            .disabled(isBusy)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 46)
        // Connecting or disconnecting grows or shrinks the row instead of snapping.
        .animation(reduceMotion ? nil : SongbirdMotion.list, value: connections[service])
    }

    private func buttonTitle(_ service: ScrobblingService) -> String {
        if refused.contains(service) { return String(localized: "Connect Again") }
        return connections[service] == nil ? String(localized: "Connect") : String(localized: "Disconnect")
    }
}

private struct ListenBrainzConnectionView: View {
    let accountID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?
    @FocusState private var tokenFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    BrowseContentTitle(title: String(localized: "ListenBrainz"))
                    SettingsCard {
                        SecureField("User token", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("ListenBrainz user token")
                            .focused($tokenFocused)
                            .frame(minHeight: 46)
                            .padding(.horizontal, 14)
                            .wholeBoxStartsTyping { tokenFocused = true }
                        SettingsDivider()
                        Link("Find your user token", destination: URL(string: "https://listenbrainz.org/settings/")!)
                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                            .padding(.horizontal, 14)
                            .accessibilityLabel("Find your ListenBrainz user token")
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // An iPad has it in the bar, across from Cancel.
                    if !ThisDevice.isPad {
                        Button(action: connect) {
                            HStack {
                                Text(isConnecting ? String(localized: "Connecting…") : String(localized: "Connect"))
                                if isConnecting { LoadingDots(size: .small).accessibilityHidden(true) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .settingsSurface()
                        }
                        .buttonStyle(.plain)
                        .disabled(!canConnect)
                        .accessibilityLabel("Connect to ListenBrainz")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
            .reportsSheetHeight()
            .settingsTheme()
            .disabled(isConnecting)
            .phoneLandscapeReadingWidth()
            .navigationTitle("ListenBrainz")
            .hiddenNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        token = ""
                        dismiss()
                    }
                    .accessibilityLabel("Cancel ListenBrainz connection")
                }
                if ThisDevice.isPad {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action: connect) { BarButtonLabel(isConnecting ? "Connecting…" : "Connect") }
                            .disabled(!canConnect)
                            .accessibilityLabel("Connect to ListenBrainz")
                    }
                }
            }
            .tint(SongbirdColor.accent)
        }
        // A sheet of its own: the account sheet's background, which its pages show through to, isn't behind it.
        .settingsSheetTheme()
        .padSheetShape(.fitted(about: 260))
        .interactiveDismissDisabled(isConnecting)
    }

    private var canConnect: Bool {
        !isConnecting && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func connect() {
        isConnecting = true
        errorMessage = nil
        Task {
            defer { isConnecting = false }
            do {
                try await ScrobblingManager.shared.connectListenBrainz(token: token, accountID: accountID)
                token = ""
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

#if DEBUG
/// `fixture-scrobbling`, and `fixture-scrobbling:refused` with a sign-in that no longer counts: the page without an
/// account.
struct ScrobblingFixtureScreen: View {
    let query: String

    var body: some View {
        NavigationStack {
            ScrobblingContent(
                connections: [.listenBrainz: "musicfan"], refused: query == "refused" ? [.listenBrainz] : [],
                isBusy: false, connect: { _ in }, disconnect: { _ in }
            )
        }
    }
}
#endif

#Preview {
    NavigationStack {
        ScrobblingContent(
            connections: [.listenBrainz: "musicfan"], isBusy: false,
            connect: { _ in }, disconnect: { _ in }
        )
    }
}

#Preview("Sign-in no longer accepted") {
    NavigationStack {
        ScrobblingContent(
            connections: [.listenBrainz: "musicfan"], refused: [.listenBrainz], isBusy: false,
            connect: { _ in }, disconnect: { _ in }
        )
    }
}

#Preview("Connect ListenBrainz") {
    ListenBrainzConnectionView(accountID: UUID())
}
