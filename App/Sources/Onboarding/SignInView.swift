import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

struct SignInView: View {
    let server: ServerSummary
    var detection: DetectedMusicServer? = nil
    var allowsInsecureHTTP = false
    /// The headers the server was found with, for one behind a protected address; sign-in sends and saves them.
    var customHeaders = CustomHeaders()
    /// The certificates the listener trusted to reach the server, such as a self-signed one; sign-in saves them
    /// with the account, whatever kind of server it is.
    var trustedCertificates = ServerTrustPins()
    /// Filled in when signing in again to an account already here.
    var initialUsername = ""
    let onSignedIn: () -> Void
    let onQuickConnect: () -> Void

    @Environment(AccountManager.self) private var accounts
    @State private var users: [PublicUser] = []
    @State private var userImageTags: [String: String] = [:]
    @State private var username = ""
    @State private var password = ""
    @State private var isSigningIn = false
    @State private var signInTask: Task<Void, Never>?
    @State private var signInRequest: UUID?
    @State private var errorMessage: String?
    @State private var quickConnectAvailable = false
    @State private var usesAPIKey = false
    @FocusState private var focusedField: Field?
    @AccessibilityFocusState(for: .voiceOver) private var errorIsFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    enum Field { case username, password }

    /// The name of the page's main button for scrolling to it.
    private static let signInButton = "sign-in"

    var body: some View {
        ScrollViewReader { page in
            content
                // The keyboard would lie over the button that comes after the password, and so would it once a message
                // pushes the button down.
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentInsets.bottom + $0.contentSize.height }) {
                    before, now in
                    // On its side the phone has room for little more than the line that is typed in.
                    guard now > before, focusedField != nil, verticalSizeClass != .compact else { return }
                    withAnimation(SongbirdMotion.list) { page.scrollTo(Self.signInButton, anchor: .bottom) }
                }
        }
        .onboardingCentersOnPad()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Sign In")
        .hiddenNavigationTitle()
        .onboardingPage()
        .task {
            #if DEBUG
            if UITestSupport.route?.isOnboarding == true {
                quickConnectAvailable = detection?.kind != .subsonic
                return
            }
            #endif
            guard detection?.kind != .subsonic else { return }
            // Side by side: a slow list of users must not hold Quick Connect back.
            async let hasQuickConnect = offersQuickConnect()
            async let listed = publicUsers()
            quickConnectAvailable = await hasQuickConnect
            users = await listed ?? users
        }
        .onChange(of: username) { errorMessage = nil }
        .onAppear { if username.isEmpty { username = initialUsername } }
        .onChange(of: password) { errorMessage = nil }
        .onDisappear {
            signInTask?.cancel()
            signInTask = nil
            signInRequest = nil
            isSigningIn = false
        }
        #if DEBUG
        .debugRouteLoaded("onboarding-signin")
        #endif
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SongbirdSpacing.xl) {
                OnboardingHeading(title: "Sign In")
                serverCard

                if isInsecure { InsecureSignInBanner(offersQuickConnect: quickConnectAvailable) }

                if !users.isEmpty && !isInsecure {
                    VStack(alignment: .leading, spacing: SongbirdSpacing.m) {
                        Text("WHO'S LISTENING?")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.onboardingSoft)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: SongbirdSpacing.l) {
                                ForEach(users) { user in
                                    Button {
                                        username = user.name
                                        focusedField = .password
                                    } label: {
                                        VStack(spacing: 6) {
                                            InitialAvatar(
                                                name: user.name,
                                                imageURL: UserImage(connection: publicConnection)
                                                    .url(userId: user.id, tag: userImageTags[user.id], size: 192),
                                                size: 60
                                            )
                                            .overlay {
                                                Circle().strokeBorder(
                                                    .primary, lineWidth: username == user.name ? 3 : 0
                                                )
                                                .padding(-5)
                                            }
                                            Text(user.name)
                                                .font(.footnote.weight(.semibold))
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(user.name)
                                    .accessibilityAddTraits(username == user.name ? .isSelected : [])
                                }
                            }
                            .padding(6)
                        }
                    }
                    .task(id: users) {
                        userImageTags = (try? await UserImage(connection: publicConnection).publicTags()) ?? [:]
                    }
                }

                OnboardingBox {
                    OnboardingField(symbol: "person.fill") {
                        focusedField = .username
                    } field: {
                        TextField("Username", text: $username, prompt: prompt("Username"))
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .username)
                            .accessibilityLabel("Username")
                            .submitLabel(.next)
                            .onSubmit { focusedField = .password }
                    }
                    OnboardingField(symbol: "key.fill") {
                        focusedField = .password
                    } field: {
                        SecureField(
                            usesAPIKey ? "API key" : "Password", text: $password,
                            prompt: prompt(usesAPIKey ? "API key" : "Password")
                        )
                        .textContentType(usesAPIKey ? nil : .password)
                        .focused($focusedField, equals: .password)
                        .accessibilityLabel(usesAPIKey ? String(localized: "API key") : String(localized: "Password"))
                        .submitLabel(.go)
                        .onSubmit { signIn() }
                    }
                    if detection?.supportsAPIKey == true {
                        Toggle("Use API key", isOn: $usesAPIKey)
                            .padding(.horizontal, OnboardingPane.margin)
                            .padding(.vertical, SongbirdSpacing.s)
                            .frame(minHeight: 52)
                            .accessibilityLabel("Use an OpenSubsonic API key")
                            .onChange(of: usesAPIKey) { password = "" }
                    }
                }

                if let errorMessage {
                    OnboardingError(message: errorMessage)
                        .accessibilityFocused($errorIsFocused)
                }

                VStack(spacing: 0) {
                    Button(action: signIn) {
                        if isSigningIn {
                            LoadingDots(size: .small, color: OnboardingLook(colorScheme).onButton)
                        } else {
                            Text("Sign In").fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .buttonStyle(.onboarding(isBusy: isSigningIn))
                    .accessibilityLabel("Sign In")
                    .accessibilityValue(errorMessage ?? "")
                    .accessibilityActions {
                        if errorMessage != nil {
                            Button("Read sign-in error") { errorIsFocused = true }
                        }
                    }
                    // A password can be empty on Jellyfin, a key can't.
                    .disabled(typedName.isEmpty || (usesAPIKey && password.isEmpty) || isSigningIn)
                    // Part of what is scrolled to, so the button doesn't stand on the keyboard's edge.
                    .padding(.bottom, SongbirdSpacing.m)
                    .id(Self.signInButton)

                    if quickConnectAvailable {
                        Button(action: onQuickConnect) {
                            Label("Use Quick Connect", systemImage: QuickConnectSign.symbol)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.onboardingGlass)
                        .transition(.opacity)
                    }
                }
                .padding(.bottom, quickConnectAvailable ? 0 : -SongbirdSpacing.m)
                .animation(SongbirdMotion.quick, value: quickConnectAvailable)

                if !isInsecure {
                    Text("Your password only goes to your own server.")
                        .font(.footnote)
                        .foregroundStyle(.onboardingSoft)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SongbirdSpacing.xxl)
            .padding(.top, SongbirdSpacing.m)
            .padding(.bottom, SongbirdSpacing.l)
            .onboardingWidth()
        }
    }

    private func prompt(_ text: LocalizedStringKey) -> Text {
        Text(text).foregroundStyle(OnboardingLook(colorScheme).faint)
    }

    /// Which server this signs in to, and whether the way there is encrypted.
    private var serverCard: some View {
        HStack(spacing: SongbirdSpacing.m) {
            Image(systemName: "server.rack")
                .font(.subheadline.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 34, height: 34)
                .background(OnboardingLook(colorScheme).box, in: .rect(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(server.address.host() ?? server.name)
                    .font(.subheadline.weight(.semibold))
                    // An address broken in two reads like two.
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .truncationMode(.middle)
                if let detection {
                    Text(serverDescription(detection))
                        .font(.footnote)
                        .foregroundStyle(.onboardingSoft)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if isInsecure {
                Image(systemName: "lock.open")
                    .foregroundStyle(InsecureConnectionStyle.red)
            } else if server.address.scheme?.lowercased() == "https" {
                Image(systemName: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.onboardingSoft)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .modifier(OnboardingPane())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            isInsecure
                ? String(localized: "\(server.address.host() ?? server.name), Not secure")
                : server.address.host() ?? server.name
        )
        .accessibilityValue(detection.map(serverDescription) ?? "")
    }

    private var isInsecure: Bool {
        TransportSecurityPolicy.requiresInsecureHTTPApproval(server.address)
    }

    private func serverDescription(_ detection: DetectedMusicServer) -> String {
        let product = [detection.productName, server.version].compactMap { $0 }.joined(separator: " ")
        switch detection.kind {
        case .jellyfin: return product
        case .allstarr:
            return detection.productName.localizedCaseInsensitiveContains("allstarr")
                ? product : "\(product) · allstarr"
        case .subsonic:
            let kind = detection.isOpenSubsonic ? "OpenSubsonic" : "Subsonic"
            return detection.productName.caseInsensitiveCompare(kind) == .orderedSame ? product : "\(product) · \(kind)"
        }
    }

    private var authentication: any ServerAuthenticating {
        accounts.authentication(
            at: server.address, allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders)
    }

    private var publicConnection: JellyfinConnection {
        accounts.signInConnection(
            at: server.address, allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders)
    }

    /// The people the server lists for sign-in, or nil when it couldn't be asked. An unencrypted connection shows
    /// none.
    private func publicUsers() async -> [PublicUser]? {
        guard !isInsecure else { return [] }
        return try? await authentication.publicUsers(at: server.address)
    }

    /// Whether the server, plain Jellyfin or allstarr, has Quick Connect on. One missed answer is asked for again,
    /// since without one the button never shows.
    private func offersQuickConnect() async -> Bool {
        for _ in 0..<2 {
            do {
                return try await authentication.isQuickConnectEnabled(at: server.address)
            } catch {
                guard KeptLibraryWrites.isUnreachable(error), !Task.isCancelled else { return false }
            }
        }
        return false
    }

    /// The name without the space a keyboard suggestion or a paste leaves after it. No server allows one at a name's
    /// end, and with it the right password was turned down.
    private var typedName: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func signIn() {
        let username = typedName
        guard !username.isEmpty, !(usesAPIKey && password.isEmpty), !isSigningIn else { return }
        let request = UUID()
        signInRequest = request
        isSigningIn = true
        errorMessage = nil
        errorIsFocused = false
        signInTask = Task {
            defer {
                if signInRequest == request {
                    isSigningIn = false
                    signInTask = nil
                    signInRequest = nil
                }
            }
            do {
                try Task.checkCancellation()
                if let detection {
                    if usesAPIKey {
                        try await accounts.signIn(
                            server: detection, username: username, apiKey: password,
                            allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders,
                            trustedCertificates: trustedCertificates
                        )
                    } else {
                        try await accounts.signIn(
                            server: detection, username: username, password: password,
                            allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders,
                            trustedCertificates: trustedCertificates
                        )
                    }
                } else {
                    let result = try await authentication.signIn(
                        at: server.address, username: username, password: password)
                    try Task.checkCancellation()
                    guard signInRequest == request else { return }
                    try await accounts.addAccount(
                        server: server, result: result, allowsInsecureHTTP: allowsInsecureHTTP,
                        customHeaders: customHeaders, trustedCertificates: trustedCertificates
                    )
                }
                try Task.checkCancellation()
                guard signInRequest == request else { return }
                password = ""
                onSignedIn()
            } catch {
                guard !Task.isCancelled, signInRequest == request else { return }
                reportError(SignInFailure.message(for: error, usesAPIKey: usesAPIKey))
            }
        }
    }

    private func reportError(_ message: String) {
        errorMessage = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}
