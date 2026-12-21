import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

#if DEBUG
import Persistence
#endif

/// Welcome → allstarr intro → find your server → sign in (→ Quick Connect).
/// Additional accounts start with discovery and share the same explanation of server features.
struct OnboardingFlow: View {
    let startsWithIntro: Bool
    /// The account whose sign-in the server no longer takes: its address, headers and name are filled in.
    var signingInAgain: Account?
    var onCancel: (() -> Void)? = nil
    var onFinished: () -> Void = {}

    @Environment(AccountManager.self) private var accounts
    @State private var path: [Step] = []
    /// Owns the certificates trusted while signing in (`ServerTrust`): they let this flow's requests through from
    /// the search for the server until the account, which then owns them, is saved or the flow is left.
    @State private var trustAttempt = UUID()

    enum Step: Hashable {
        case allstarrIntro
        case findServer
        // The headers of a protected address travel with the server they found, until the account keeps them,
        // and so do the certificates the listener trusted to reach it.
        case accountFeatures(
            DetectedMusicServer, allowsInsecureHTTP: Bool = false, customHeaders: CustomHeaders = CustomHeaders(),
            trustedCertificates: ServerTrustPins = ServerTrustPins()
        )
        case signIn(
            DetectedMusicServer, allowsInsecureHTTP: Bool = false, customHeaders: CustomHeaders = CustomHeaders(),
            trustedCertificates: ServerTrustPins = ServerTrustPins()
        )
        case quickConnect(
            DetectedMusicServer, allowsInsecureHTTP: Bool = false, customHeaders: CustomHeaders = CustomHeaders(),
            trustedCertificates: ServerTrustPins = ServerTrustPins()
        )
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if startsWithIntro {
                    WelcomeView { path.append(.allstarrIntro) }
                } else {
                    FindServerView(
                        address: signingInAgain.flatMap { accounts.activeAddress[$0.id] ?? $0.addresses.first }?
                            .absoluteString ?? "",
                        customHeaders: signingInAgain.map { accounts.customHeaders(for: $0.id) } ?? CustomHeaders(),
                        trustAttempt: trustAttempt, onFound: foundServer
                    )
                    .toolbar {
                        if path.isEmpty, let onCancel {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel", action: onCancel)
                            }
                        }
                    }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationDestination(for: Step.self) { step in
                Group {
                    switch step {
                    case .allstarrIntro:
                        AllstarrIntroView { path.append(.findServer) }
                    case .findServer:
                        FindServerView(trustAttempt: trustAttempt, onFound: foundServer)
                    case .accountFeatures(
                        let server, let allowsInsecureHTTP, let customHeaders, let trustedCertificates):
                        AllstarrIntroView(showsPageDots: false) {
                            path.append(
                                .signIn(
                                    server, allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders,
                                    trustedCertificates: trustedCertificates
                                ))
                        }
                    case .signIn(let server, let allowsInsecureHTTP, let customHeaders, let trustedCertificates):
                        SignInView(
                            server: server.summary, detection: server, allowsInsecureHTTP: allowsInsecureHTTP,
                            customHeaders: customHeaders, trustedCertificates: trustedCertificates,
                            initialUsername: signingInAgain?.userName ?? "", onSignedIn: onFinished
                        ) {
                            path.append(
                                .quickConnect(
                                    server, allowsInsecureHTTP: allowsInsecureHTTP,
                                    customHeaders: customHeaders,
                                    trustedCertificates: trustedCertificates
                                ))
                        }
                    case .quickConnect(let server, let allowsInsecureHTTP, let customHeaders, let trustedCertificates):
                        QuickConnectView(
                            detection: server, allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders,
                            trustedCertificates: trustedCertificates, onSignedIn: onFinished
                        )
                    }
                }
                .hiddenNavigationTitle()
            }
        }
        // Adding a server is something the listener asks for: it reaches the network whatever the current
        // account's Offline mode says.
        .onAppear { OfflineGate.signInAppeared() }
        .onDisappear {
            OfflineGate.signInDisappeared()
            // Trust given for a sign-in that wasn't finished ends here; a saved account keeps its own.
            ServerTrust.shared.removePins(for: trustAttempt)
        }
        #if DEBUG
        .task {
            guard UITestSupport.route?.isOnboarding == true,
                UITestRouteSession.shared.begin() != nil
            else { return }
            UITestRouteSession.shared.applied()
        }
        #endif
    }

    private func foundServer(
        _ server: DetectedMusicServer, allowsInsecureHTTP: Bool, customHeaders: CustomHeaders,
        trustedCertificates: ServerTrustPins
    ) {
        if !startsWithIntro, signingInAgain == nil, server.kind != .allstarr {
            path.append(
                .accountFeatures(
                    server, allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders,
                    trustedCertificates: trustedCertificates
                ))
        } else {
            path.append(
                .signIn(
                    server, allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders,
                    trustedCertificates: trustedCertificates
                ))
        }
    }
}

#if DEBUG
extension OnboardingFlow {
    init(debugRoute route: UITestSupport.Route) {
        self.init(startsWithIntro: true)
        let server = DetectedMusicServer(summary: OnboardingSampleData.server, kind: .jellyfin, productName: "Jellyfin")
        let steps: [Step] =
            switch route.name {
            case "onboarding-allstarr": [.allstarrIntro]
            case "onboarding-server": [.allstarrIntro, .findServer]
            case "onboarding-signin": [.allstarrIntro, .findServer, .signIn(server)]
            case "onboarding-quickconnect":
                [.allstarrIntro, .findServer, .signIn(server), .quickConnect(server)]
            default: []
            }
        _path = State(initialValue: steps)
    }
}

private enum OnboardingSampleData {
    static let server = ServerSummary(
        id: "onboarding-home", name: "Home Server", version: nil,
        address: URL(string: "http://192.0.2.10:8096")!
    )
    static let insecureServer = ServerSummary(
        id: "onboarding-remote", name: "Music", version: nil,
        address: URL(string: "http://music.example.com")!
    )
}

private struct OnboardingPreview<Content: View>: View {
    @State private var accounts: AccountManager
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        let identity = ClientIdentity(version: "1.0", deviceName: "Preview", deviceId: "onboarding-preview")
        _accounts = State(
            initialValue: AccountManager(
                database: try! .makeInMemory(), tokens: InMemoryTokenStore(), identity: identity,
                auth: OnboardingPreviewAuth()
            ))
        self.content = content()
    }

    var body: some View {
        NavigationStack { content }
            .environment(accounts)
    }
}

private struct OnboardingPreviewAuth: ServerAuthenticating {
    func publicUsers(at address: URL) async throws -> [PublicUser] {
        [
            PublicUser(id: "sam", name: "Sam", hasPassword: true),
            PublicUser(id: "taylor", name: "Taylor", hasPassword: true),
        ]
    }

    func signIn(at address: URL, username: String, password: String) async throws -> SignInResult {
        throw ServerError.unreachable
    }

    func isQuickConnectEnabled(at address: URL) async throws -> Bool { true }

    func startQuickConnect(at address: URL) async throws -> QuickConnectSession {
        QuickConnectSession(code: "123456", secret: "")
    }

    func isQuickConnectApproved(at address: URL, secret: String) async throws -> Bool { false }

    func finishQuickConnect(at address: URL, secret: String) async throws -> SignInResult {
        throw ServerError.unreachable
    }
}

#Preview("Sign In") {
    OnboardingPreview {
        SignInView(server: OnboardingSampleData.server, onSignedIn: {}, onQuickConnect: {})
    }
}

#Preview("Sign in · Accessibility") {
    OnboardingPreview {
        SignInView(server: OnboardingSampleData.server, onSignedIn: {}, onQuickConnect: {})
    }
    .dynamicTypeSize(.accessibility5)
}

#Preview("Sign in · Navidrome") {
    let server = ServerSummary(
        id: "preview-navidrome", name: "Navidrome", version: "0.64",
        address: URL(string: "https://music.example.com")!
    )
    OnboardingPreview {
        SignInView(
            server: server,
            detection: DetectedMusicServer(
                summary: server, kind: .subsonic, productName: "Navidrome", isOpenSubsonic: true, supportsAPIKey: true
            ),
            onSignedIn: {}, onQuickConnect: {}
        )
    }
}

#Preview("Sign in · Navidrome · Accessibility") {
    let server = ServerSummary(
        id: "preview-navidrome", name: "Navidrome", version: "0.64",
        address: URL(string: "https://music.example.com")!
    )
    OnboardingPreview {
        SignInView(
            server: server,
            detection: DetectedMusicServer(
                summary: server, kind: .subsonic, productName: "Navidrome", isOpenSubsonic: true, supportsAPIKey: true
            ),
            onSignedIn: {}, onQuickConnect: {}
        )
    }
    .dynamicTypeSize(.accessibility5)
}

#Preview("Sign in · Not secure") {
    OnboardingPreview {
        SignInView(
            server: OnboardingSampleData.insecureServer, allowsInsecureHTTP: true, onSignedIn: {}, onQuickConnect: {})
    }
}

#Preview("Sign in · Not secure · Accessibility") {
    OnboardingPreview {
        SignInView(
            server: OnboardingSampleData.insecureServer, allowsInsecureHTTP: true, onSignedIn: {}, onQuickConnect: {})
    }
    .dynamicTypeSize(.accessibility5)
}

#Preview("Quick Connect") {
    OnboardingPreview {
        QuickConnectView(
            detection: DetectedMusicServer(summary: OnboardingSampleData.server), onSignedIn: {})
    }
}

#Preview("Quick Connect · Accessibility") {
    OnboardingPreview {
        QuickConnectView(
            detection: DetectedMusicServer(summary: OnboardingSampleData.server), onSignedIn: {})
    }
    .dynamicTypeSize(.accessibility5)
}
#endif
