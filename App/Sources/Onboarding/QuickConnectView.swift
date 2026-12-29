import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

struct QuickConnectView: View {
    /// What was found at the address, so an allstarr server is saved as one from the start.
    let detection: DetectedMusicServer
    var allowsInsecureHTTP = false
    /// The headers the server was found with, for one behind a protected address; sign-in sends and saves them.
    var customHeaders = CustomHeaders()
    /// The certificates the listener trusted to reach the server; sign-in saves them with the account.
    var trustedCertificates = ServerTrustPins()
    let onSignedIn: () -> Void

    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @State private var session: QuickConnectSession?
    @State private var errorMessage: String?
    /// Off where asking again can't help: the server has Quick Connect turned off.
    @State private var offersNewCode = true
    /// Counts the codes asked for; each new one starts the wait again.
    @State private var attempt = 0

    private var server: ServerSummary { detection.summary }

    private var code: String? {
        #if DEBUG
        if UITestSupport.route?.isOnboarding == true { return "123456" }
        #endif
        return session?.code
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SongbirdSpacing.xl) {
                OnboardingHeading(
                    title: "Quick Connect", detail: "Approve Songbird on a device that's already signed in.")

                VStack(spacing: SongbirdSpacing.l) {
                    if let code {
                        CodeDigits(code: code)
                        CopyCodeButton(code: code)
                        if errorMessage == nil { waiting }
                    } else if errorMessage == nil {
                        LoadingDots(color: .primary)
                            .frame(minHeight: 64)
                            .accessibilityLabel("Getting a code")
                    }
                    if let errorMessage { OnboardingError(message: errorMessage) }
                }
                .frame(maxWidth: .infinity)

                OnboardingBox {
                    Step(
                        number: 1,
                        text: ThisDevice.isPad
                            ? String(localized: "Open Jellyfin, or Songbird on another device, where you're signed in.")
                            : String(localized: "Open Jellyfin, or Songbird on another iPhone, where you're signed in.")
                    )
                    Step(
                        number: 2,
                        text: String(
                            localized:
                                "In Jellyfin, go to your profile, then Quick Connect. In Songbird, go to Settings, then Accounts."
                        ))
                    Step(number: 3, text: String(localized: "Enter this code. Songbird signs in by itself."))
                }

                if buttonsFollowContent {
                    buttons
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SongbirdSpacing.xxl)
            .padding(.top, SongbirdSpacing.m)
            .padding(.bottom, SongbirdSpacing.l)
            .onboardingWidth()
        }
        .onboardingCentersOnPad()
        .onboardingFoot(isShown: !buttonsFollowContent) { buttons }
        .onboardingPage()
        .task(id: attempt) {
            #if DEBUG
            if UITestSupport.route?.isOnboarding == true { return }
            #endif
            await run()
        }
        #if DEBUG
        .debugRouteLoaded("onboarding-quickconnect")
        #endif
    }

    private var buttonsFollowContent: Bool {
        OnboardingButtons.followContent(dynamicTypeSize, isPhoneLandscape: isPhoneLandscape)
    }

    private var waiting: some View {
        // Beside large words the dots were pushed out of the page.
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: SongbirdSpacing.s)) : AnyLayout(HStackLayout(spacing: SongbirdSpacing.s))
        return layout {
            LoadingDots(size: .small, color: .primary)
                .accessibilityHidden(true)
            Text("Waiting for approval…")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(.onboardingSoft)
    }

    private var buttons: some View {
        VStack(spacing: SongbirdSpacing.m) {
            if errorMessage != nil, offersNewCode {
                Button {
                    errorMessage = nil
                    attempt += 1
                } label: {
                    Text("Get New Code").fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.onboarding)
            }
            cancelButton
        }
    }

    private var cancelButton: some View {
        Button {
            dismiss()
        } label: {
            Text("Cancel").fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.onboardingGlass)
    }

    private func run() async {
        do {
            let authentication = accounts.authentication(
                at: server.address, allowsInsecureHTTP: allowsInsecureHTTP, customHeaders: customHeaders
            )
            let started = try await authentication.startQuickConnect(at: server.address)
            try Task.checkCancellation()
            session = started
            // Poll every 3 s for up to 10 minutes; leaving the screen cancels the task.
            for _ in 0..<200 {
                try await Task.sleep(for: .seconds(3))
                let result: SignInResult
                do {
                    guard
                        try await authentication.isQuickConnectApproved(at: server.address, secret: started.secret)
                    else { continue }
                    result = try await authentication.finishQuickConnect(at: server.address, secret: started.secret)
                } catch  where KeptLibraryWrites.isUnreachable(error) || error as? ServerError == .serverProblem {
                    // One missed answer, as when approving in another app on this phone; the code is still good.
                    continue
                }
                try await accounts.addAccount(
                    server: detection, result: result, allowsInsecureHTTP: allowsInsecureHTTP,
                    customHeaders: customHeaders, trustedCertificates: trustedCertificates
                )
                onSignedIn()
                return
            }
            fail(ServerError.quickConnectExpired)
        } catch {
            guard !Task.isCancelled else { return }
            fail(error)
        }
    }

    /// A code that can't be used any more goes away with the reason in its place.
    private func fail(_ error: any Error) {
        let message = SignInFailure.message(for: error)
        session = nil
        offersNewCode = error as? ServerError != .quickConnectDisabled
        errorMessage = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

/// The code to type in elsewhere, a pane for each digit and a wider gap in its middle.
private struct CodeDigits: View {
    let code: String
    @ScaledMetric(relativeTo: .largeTitle) private var digitSize: CGFloat = 34

    var body: some View {
        HStack(spacing: 7) {
            ForEach(Array(code.enumerated()), id: \.offset) { place, digit in
                Text(String(digit))
                    .font(.system(size: digitSize, weight: .bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .padding(.horizontal, SongbirdSpacing.xs)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .modifier(OnboardingPane(corner: 13))
                    .padding(.leading, place > 0 && place * 2 == code.count ? 10 : 0)
            }
        }
        .frame(maxWidth: 354)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
    }
}

/// Puts the code on the clipboard, for a Jellyfin that is open on this same device.
private struct CopyCodeButton: View {
    let code: String
    /// How often it was pressed; each press shows its answer anew.
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = code
            copies += 1
            UIAccessibility.post(notification: .announcement, argument: String(localized: "Copied"))
        } label: {
            ZStack {
                // Both words take their room, so the button keeps its size.
                label("Copy Code", symbol: "doc.on.doc").opacity(isCopied ? 0 : 1)
                label("Copied", symbol: "checkmark").opacity(isCopied ? 1 : 0)
            }
            .padding(.horizontal, SongbirdSpacing.l)
            .frame(minHeight: 44)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copy Code")
        .sensoryFeedback(.success, trigger: copies)
        .animation(SongbirdMotion.quick, value: isCopied)
        .task(id: copies) {
            guard copies > 0 else { return }
            isCopied = true
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isCopied = false
        }
    }

    private func label(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
    }
}

private struct Step: View {
    let number: Int
    let text: String
    @ScaledMetric(relativeTo: .subheadline) private var numberSize: CGFloat = 22
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: SongbirdSpacing.m) {
            Text(number.formatted())
                .font(.caption.bold())
                .frame(width: numberSize, height: numberSize)
                .background(OnboardingLook(colorScheme).line, in: .circle)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, OnboardingPane.margin)
        .padding(.vertical, 11)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(number). \(text)")
    }
}
