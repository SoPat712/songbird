import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

struct FindServerView: View {
    /// The sign-in attempt that owns whatever certificate is trusted here (`ServerTrust`). The flow around this
    /// screen names it and ends it, since sign-in goes on with the same trust on the screens after this one.
    let trustAttempt: UUID
    /// The server found, the custom headers it was reached with, and the certificates the listener trusted to reach it.
    let onFound: (DetectedMusicServer, CustomHeaders, ServerTrustPins) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @State private var address = ""
    @State private var isChecking = false
    @State private var errorMessage: String?
    /// The search has run long enough to say that it is still going.
    @State private var isTakingLong = false
    @State private var checkTask: Task<Void, Never>?
    @State private var checkRequest: UUID?
    @State private var isVisible = false
    /// The search iOS kept off the home network, to be made again when the app is next active.
    @State private var refusedSearch: RefusedSearch?
    /// How often the app became active, which it does when a question of iOS's own is answered.
    @State private var activations = 0
    @Environment(\.scenePhase) private var scenePhase
    /// Headers a protected address asks for, such as Cloudflare Access service tokens (Advanced). They go with
    /// the search for the server and with sign-in, and are saved with the account.
    @State private var customHeaders = CustomHeaders()
    @State private var editingCustomHeaders = false
    /// Certificates iOS doesn't trust that the listener chose to trust for this server, such as a self-signed
    /// one. Like the headers, they go with the search and with sign-in, and are saved with the account.
    @State private var trustedCertificates = ServerTrustPins()
    /// The certificate a search was turned away with, shown for the listener to trust or not.
    @State private var certificateQuestion: CertificateQuestion?
    /// Whether the question closed because the certificate was trusted, not because the listener backed out.
    @State private var answeredCertificateQuestion = false
    @FocusState private var addressFocused: Bool
    @AccessibilityFocusState(for: .voiceOver) private var errorIsFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 32
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16

    init(
        address: String = "", customHeaders: CustomHeaders = CustomHeaders(), trustAttempt: UUID,
        onFound: @escaping (DetectedMusicServer, CustomHeaders, ServerTrustPins) -> Void
    ) {
        _address = State(initialValue: address)
        _customHeaders = State(initialValue: customHeaders)
        self.trustAttempt = trustAttempt
        self.onFound = onFound
    }

    /// The first look at a home address makes iOS ask about the local network, and it turns the search away while its
    /// question is still on screen: the listener tapped Allow and read that Songbird can't use the home network.
    private struct RefusedSearch {
        let input: String?
        let tryingHTTPS: Bool
    }

    /// What iOS wouldn't trust, and the search to make again once the listener does.
    private struct CertificateQuestion: Identifiable {
        let id = UUID()
        let host: String
        let certificate: ServerCertificate
        let input: String?
        let tryingHTTPS: Bool
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: insecureAddress == nil ? SongbirdSpacing.xl : 24) {
                VStack(alignment: .leading, spacing: SongbirdSpacing.s) {
                    Text("Connect to your server")
                        .font(insecureAddress == nil ? .largeTitle.bold() : .system(size: titleSize, weight: .heavy))
                    Text("Enter the address you open your music server with.")
                        .font(insecureAddress == nil ? .body : .system(size: bodySize))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: SongbirdSpacing.s) {
                    Text("SERVER ADDRESS")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Image(systemName: insecureAddress == nil ? "globe" : "lock.open")
                            .foregroundStyle(insecureAddress == nil ? Color.secondary : InsecureConnectionStyle.red)
                            .accessibilityHidden(true)
                        TextField("music.example.com", text: $address)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.continue)
                            .focused($addressFocused)
                            .accessibilityLabel("Server address")
                            .onSubmit { continueConnecting() }
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 52)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.control))
                    .overlay {
                        RoundedRectangle(cornerRadius: SongbirdRadius.control)
                            .strokeBorder(
                                insecureAddress == nil
                                    ? (addressFocused ? SongbirdColor.accent : .clear) : InsecureConnectionStyle.red,
                                lineWidth: 2)
                    }
                    .wholeBoxStartsTyping { addressFocused = true }
                    if insecureAddress != nil {
                        InsecureAddressWarning()
                            .padding(.top, 6)
                        Text("Addresses on your home network, like 192.168.1.20 or nas.local, don't need HTTPS.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 2)
                            .padding(.top, 2)
                    } else {
                        Text("You can add a second address later.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityFocused($errorIsFocused)
                    } else if isTakingLong {
                        Text("Still looking for your server…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    advancedRow
                }

                if buttonsFollowContent {
                    continueButton
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SongbirdSpacing.xxl)
            .padding(.top, SongbirdSpacing.xl)
            .padding(.bottom, SongbirdSpacing.l)
            .onboardingWidth()
        }
        .onboardingCentersOnPad()
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !buttonsFollowContent {
                OnboardingBottomArea {
                    continueButton
                        .padding(.horizontal, SongbirdSpacing.xxl)
                        .padding(.bottom, SongbirdSpacing.s)
                }
            }
        }
        .sheet(item: $certificateQuestion, onDismiss: { certificateQuestionClosed() }) { question in
            CertificateSheet(host: question.host, certificate: question.certificate, purpose: .untrusted) {
                trust(question)
            }
        }
        .onChange(of: address) {
            cancelCheck()
            errorMessage = nil
        }
        .onChange(of: customHeaders) { _, _ in
            cancelCheck()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            activations += 1
            if let refusedSearch { check(input: refusedSearch.input, tryingHTTPS: refusedSearch.tryingHTTPS) }
        }
        .task(id: isChecking) {
            isTakingLong = false
            guard isChecking else { return }
            guard (try? await Task.sleep(for: .seconds(5))) != nil, !Task.isCancelled else { return }
            isTakingLong = true
        }
        .onAppear {
            isVisible = true
            #if DEBUG
            if UITestSupport.route?.isOnboarding == true { return }
            #endif
            addressFocused = true
        }
        .onDisappear {
            isVisible = false
            checkRequest = nil
            checkTask?.cancel()
            checkTask = nil
            isChecking = false
        }
        #if DEBUG
        .debugRouteLoaded("onboarding-server")
        #endif
    }

    private var buttonsFollowContent: Bool {
        OnboardingButtons.followContent(dynamicTypeSize, isPhoneLandscape: isPhoneLandscape)
    }

    private var insecureAddress: URL? {
        guard let url = ServerProbe.candidates(for: address).first,
            TransportSecurityPolicy.requiresInsecureHTTPApproval(url)
        else { return nil }
        return url
    }

    /// A quiet way to the settings few servers need: the headers of a protected address.
    private var advancedRow: some View {
        Button {
            addressFocused = false
            editingCustomHeaders = true
        } label: {
            HStack(spacing: 6) {
                Text("Advanced")
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !customHeaders.isEmpty {
                    Text("Custom Headers: \(customHeaders.count)")
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isChecking)
        .accessibilityHint("Custom headers for a server behind a protected address")
        .sheet(isPresented: $editingCustomHeaders) {
            CustomHeadersEditor(headers: customHeaders) { customHeaders = $0 }
        }
    }

    private var continueButton: some View {
        Button {
            continueConnecting()
        } label: {
            if isChecking {
                LoadingDots(size: .small, color: SongbirdColor.onAccent)
            } else {
                Text(insecureAddress == nil ? String(localized: "Continue") : String(localized: "Try HTTPS Instead"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.songbirdPrimary)
        .accessibilityLabel(
            insecureAddress == nil ? String(localized: "Continue") : String(localized: "Try HTTPS Instead")
        )
        .accessibilityValue(errorMessage ?? "")
        .accessibilityActions {
            if errorMessage != nil {
                Button("Read connection error") { errorIsFocused = true }
            }
        }
        .disabled(address.isEmpty || isChecking)
    }

    private func continueConnecting() {
        if let insecureAddress { tryHTTPS(insecureAddress) } else { check() }
    }

    private func tryHTTPS(_ url: URL) {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        components.scheme = "https"
        guard let https = components.url else { return }
        check(input: https.absoluteString, tryingHTTPS: true)
    }

    private func cancelCheck() {
        checkRequest = nil
        checkTask?.cancel()
        checkTask = nil
        isChecking = false
        refusedSearch = nil
    }

    private func check(input: String? = nil, tryingHTTPS: Bool = false) {
        guard isVisible, !isChecking else { return }
        errorIsFocused = false
        let candidates = ServerProbe.candidates(for: input ?? address)
        guard !candidates.isEmpty else {
            reportError(ServerError.badAddress.localizedDescription)
            return
        }
        isChecking = true
        errorMessage = nil
        refusedSearch = nil
        let activationsBefore = activations
        let request = UUID()
        let policy = TransportSecurityPolicy()
        let headers = customHeaders
        let probe = ServerProbe(customHeaders: headers)
        // Trust given on this screen holds for the address it was given for; another address starts without it.
        let trusted = trustedCertificates.limited(to: candidates)
        trustedCertificates = trusted
        ServerTrust.shared.setPins(trusted, for: trustAttempt)
        // What these hosts presented before says nothing about this search.
        for host in Set(candidates.compactMap { ServerTrust.hostKey(for: $0) }) {
            ServerTrust.shared.forgetUntrustedCertificate(forHost: host)
        }
        checkRequest = request
        checkTask = Task {
            // Asked beside the search, so knowing why it failed takes no longer than the search itself.
            let cause = Task {
                await ServerSearchFailure.find(at: candidates[0], securityPolicy: policy, customHeaders: headers)
            }
            defer {
                cause.cancel()
                if checkRequest == request {
                    isChecking = false
                    checkTask = nil
                    checkRequest = nil
                }
            }
            do {
                let server = try await probe.firstDetected(candidates, securityPolicy: policy)
                guard !Task.isCancelled, isVisible, checkRequest == request else { return }
                onFound(server, headers, trusted)
            } catch {
                guard !Task.isCancelled, isVisible, checkRequest == request else { return }
                // A certificate iOS doesn't trust is the listener's to judge, not a connection that failed.
                if let question = Self.untrustedCertificate(
                    among: candidates, trusted: trusted, input: input, tryingHTTPS: tryingHTTPS
                ) {
                    addressFocused = false
                    certificateQuestion = question
                    return
                }
                // A protecting proxy answered in the server's place. Plain HTTP is no way round it; the headers
                // it asks for are, and they are entered under Advanced on this screen.
                if (error as? ServerError) == .accessRefused {
                    reportError(ServerError.accessRefused.localizedDescription)
                    return
                }
                // The server was found; another way of connecting won't make it newer.
                if let tooOld = error as? ServerError, case .jellyfinTooOld = tooOld {
                    reportError(tooOld.localizedDescription)
                    return
                }
                let failure = await cause.value
                guard !Task.isCancelled, isVisible, checkRequest == request else { return }
                if failure == .localNetworkDenied {
                    // Answered while the other addresses were still being tried: what this search found is out of date.
                    guard activations == activationsBefore else {
                        cancelCheck()
                        return check(input: input, tryingHTTPS: tryingHTTPS)
                    }
                    refusedSearch = RefusedSearch(input: input, tryingHTTPS: tryingHTTPS)
                }
                if tryingHTTPS || candidates.allSatisfy({ $0.scheme == "https" && !$0.isPrivateNetworkAddress }) {
                    reportError(failure.message)
                } else if failure == .offline || failure == .localNetworkDenied {
                    // Several addresses were tried here; only what holds for all of them says more than the search.
                    reportError(failure.message)
                } else {
                    reportError((error as? ServerError ?? .unreachable).localizedDescription)
                }
            }
        }
    }

    /// The certificate an HTTPS address among `candidates` was turned away with during the search that just
    /// failed, unless it is one the listener already trusted here: then something else kept the server away.
    private static func untrustedCertificate(
        among candidates: [URL], trusted: ServerTrustPins, input: String?, tryingHTTPS: Bool
    ) -> CertificateQuestion? {
        for candidate in candidates where candidate.scheme?.lowercased() == "https" {
            guard let host = ServerTrust.hostKey(for: candidate),
                let certificate = ServerTrust.shared.untrustedCertificate(forHost: host),
                trusted.certificate(forHost: host)?.fingerprint != certificate.fingerprint
            else { continue }
            return CertificateQuestion(
                host: host, certificate: certificate, input: input,
                tryingHTTPS: tryingHTTPS
            )
        }
        return nil
    }

    /// Trusts the certificate for this sign-in attempt and searches again, now let through.
    private func trust(_ question: CertificateQuestion) {
        answeredCertificateQuestion = true
        trustedCertificates.trust(question.certificate, forHost: question.host)
        certificateQuestion = nil
        check(input: question.input, tryingHTTPS: question.tryingHTTPS)
    }

    /// Says why nothing happened when the listener closed the question without trusting the certificate.
    private func certificateQuestionClosed() {
        if !answeredCertificateQuestion {
            reportError(String(localized: "Songbird didn't connect because you didn't trust this certificate."))
        }
        answeredCertificateQuestion = false
    }

    private func reportError(_ message: String) {
        errorMessage = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

#Preview("Find server") {
    NavigationStack { FindServerView(trustAttempt: UUID()) { _, _, _ in } }
}

#Preview("Find server · Accessibility") {
    NavigationStack { FindServerView(trustAttempt: UUID()) { _, _, _ in } }
        .dynamicTypeSize(.accessibility5)
}

#Preview("Find server · Not secure") {
    NavigationStack { FindServerView(address: "http://music.example.com", trustAttempt: UUID()) { _, _, _ in } }
}

#Preview("Find server · Not secure · Accessibility") {
    NavigationStack { FindServerView(address: "http://music.example.com", trustAttempt: UUID()) { _, _, _ in } }
        .dynamicTypeSize(.accessibility5)
}
