import AuthenticationServices
import DesignSystem
import Player
import ServerKit
import SwiftUI
import UIKit

struct ScrobblingView: View {
    @Environment(AccountManager.self) private var accounts
    @State private var scrobbling = ScrobblingManager.shared
    @State private var authentication = LastFMAuthentication()
    @State private var showsListenBrainz = false
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        ScrobblingContent(
            connections: accounts.currentAccountId.flatMap { scrobbling.connections[$0] } ?? [:],
            showsLastFM: LastFMConfiguration.configured != nil,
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
            authentication.cancel()
            showsListenBrainz = false
        }
        .onDisappear { authentication.cancel() }
        .alert(
            "Couldn't update scrobbling",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? String(localized: "Please try again."))
        }
    }

    private func connect(_ service: ScrobblingService) {
        guard let accountID = accounts.currentAccountId else { return }
        switch service {
        case .listenBrainz:
            showsListenBrainz = true
        case .lastFM:
            guard let configuration = LastFMConfiguration.configured else { return }
            busy = true
            Task {
                defer { busy = false }
                do {
                    let token = try await authentication.authorize(configuration)
                    guard accounts.currentAccountId == accountID else { return }
                    try await scrobbling.connectLastFM(token: token, configuration: configuration, accountID: accountID)
                } catch is CancellationError {
                    return
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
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
    let showsLastFM: Bool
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
                    if showsLastFM {
                        serviceRow(.lastFM)
                        SettingsDivider()
                    }
                    serviceRow(.listenBrainz)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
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
                    Text("Connected as \(username)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(connections[service] == nil ? String(localized: "Connect") : String(localized: "Disconnect")) {
                if connections[service] == nil { connect(service) } else { disconnect(service) }
            }
            .font(.subheadline)
            .contentTransition(.opacity)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel(
                connections[service] == nil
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
}

private struct ListenBrainzConnectionView: View {
    let accountID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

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
                            .frame(minHeight: 46)
                            .padding(.horizontal, 14)
                        SettingsDivider()
                        Link("Find your user token", destination: URL(string: "https://listenbrainz.org/settings/")!)
                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                            .padding(.horizontal, 14)
                            .accessibilityLabel("Find your ListenBrainz user token")
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button {
                        isConnecting = true
                        errorMessage = nil
                        Task {
                            defer { isConnecting = false }
                            do {
                                try await ScrobblingManager.shared.connectListenBrainz(
                                    token: token, accountID: accountID)
                                token = ""
                                dismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    } label: {
                        HStack {
                            Text(isConnecting ? String(localized: "Connecting…") : String(localized: "Connect"))
                            if isConnecting { LoadingDots(size: .small).accessibilityHidden(true) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .settingsSurface()
                    }
                    .buttonStyle(.plain)
                    .disabled(isConnecting || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Connect to ListenBrainz")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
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
            }
            .tint(SongbirdColor.accent)
        }
        .interactiveDismissDisabled(isConnecting)
    }
}

@MainActor
private final class LastFMAuthentication: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<String, any Error>?
    private weak var window: UIWindow?
    private var state: String?

    func authorize(_ configuration: LastFMConfiguration) async throws -> String {
        cancel()
        guard
            let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .filter({ $0.activationState == .foregroundActive })
                .flatMap(\.windows).first(where: \.isKeyWindow)
        else {
            throw URLError(.cannotLoadFromNetwork)
        }
        self.window = window
        let state = UUID().uuidString
        self.state = state
        var callback = URLComponents(string: "songbird://lastfm-auth")!
        callback.queryItems = [URLQueryItem(name: "state", value: state)]
        guard let callbackURL = callback.url, let url = configuration.authorizationURL(callback: callbackURL) else {
            throw URLError(.badURL)
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "songbird") {
                [weak self] url, error in
                Task { @MainActor [weak self] in
                    self?.complete(url: url, error: error, state: state)
                }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { finish(.failure(URLError(.cannotLoadFromNetwork))) }
        }
    }

    func cancel() {
        session?.cancel()
        finish(.failure(CancellationError()))
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }

    private func complete(url: URL?, error: (any Error)?, state: String) {
        guard self.state == state else { return }
        if let error {
            if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(error))
            }
            return
        }
        guard let url, url.scheme == "songbird", url.host == "lastfm-auth",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            items.first(where: { $0.name == "state" })?.value == state,
            let token = items.first(where: { $0.name == "token" })?.value, !token.isEmpty
        else {
            finish(.failure(URLError(.userAuthenticationRequired)))
            return
        }
        finish(.success(token))
    }

    private func finish(_ result: Result<String, any Error>) {
        let continuation = continuation
        self.continuation = nil
        session = nil
        state = nil
        continuation?.resume(with: result)
    }
}

#Preview {
    NavigationStack {
        ScrobblingContent(
            connections: [.listenBrainz: "musicfan"], showsLastFM: true, isBusy: false,
            connect: { _ in }, disconnect: { _ in }
        )
    }
}

#Preview("Connect ListenBrainz") {
    ListenBrainzConnectionView(accountID: UUID())
}
