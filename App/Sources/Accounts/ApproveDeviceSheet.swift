import DesignSystem
import ServerKit
import SwiftUI
import UIKit

/// Signs in another device by the Quick Connect code it shows, opened from the current account's page. It is the other
/// side of `QuickConnectView`, where Songbird is the one that shows a code.
///
/// A device whose code is approved is in the account, so the page says whose code to enter, and only a tap on Approve
/// sends it: not the sixth digit, and not a paste.
struct ApproveDeviceSheet: View {
    /// The account the other device is signed in to.
    let userName: String
    /// Asks the server to sign in the device that shows this code.
    let approve: @MainActor (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var typed: String
    @State private var failure: String?
    @State private var isApproved: Bool
    /// The code on its way to the server. The field keeps it and the page stays until the answer: an approval can't be
    /// taken back, so the listener always hears how it ended.
    @State private var sentCode: String?
    @State private var fieldWidth: CGFloat = 0
    @FocusState private var isFocused: Bool
    @AccessibilityFocusState(for: .voiceOver) private var successIsFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var codeSize: CGFloat = 46
    @ScaledMetric(relativeTo: .largeTitle) private var markSize: CGFloat = 46

    /// Everything but the first and the last argument is for fixtures, which open the page part of the way through.
    init(
        userName: String, code: String = "", failure: QuickConnectApprovalError? = nil, isApproved: Bool = false,
        approve: @escaping @MainActor (String) async throws -> Void
    ) {
        self.userName = userName
        self.approve = approve
        _typed = State(initialValue: code)
        _failure = State(initialValue: failure?.localizedDescription)
        _isApproved = State(initialValue: isApproved)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: SongbirdSpacing.xl) {
                    VStack(alignment: .leading, spacing: SongbirdSpacing.s) {
                        BrowseContentTitle(title: String(localized: "Quick Connect"))
                        if !isApproved {
                            Text("Enter the code another device shows to sign it in as \(userName).")
                                .foregroundStyle(.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if isApproved {
                        approvedCard
                    } else {
                        codeCard
                        Label(
                            "Only approve a code from your own device. It gets into your account without a password.",
                            systemImage: "hand.raised"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if !keepsButtonInReach { button }
                }
                .padding(.horizontal, SongbirdSpacing.page)
                .padding(.bottom, SongbirdSpacing.xl)
            }
            // Above the number pad, which has no key of its own to send the code with.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if keepsButtonInReach {
                    button
                        .padButtonWidth()
                        .padding(.horizontal, SongbirdSpacing.page)
                        .padding(.top, SongbirdSpacing.s)
                        .padding(.bottom, ThisDevice.isPad ? SongbirdSpacing.xl : SongbirdSpacing.s)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .reportsSheetHeight()
            .phoneLandscapeReadingWidth()
            .settingsTheme()
            .navigationTitle("Quick Connect")
            .hiddenNavigationTitle()
            .toolbar {
                if !isApproved {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(sentCode != nil)
                    }
                }
            }
            .tint(SongbirdColor.accent)
        }
        // A sheet of its own: the account sheet's background, which its pages show through to, isn't behind it.
        .settingsSheetTheme()
        .padSheetShape(.fitted(about: 440))
        .interactiveDismissDisabled(sentCode != nil)
        .sensoryFeedback(.success, trigger: isApproved)
        .onAppear { isFocused = !isApproved }
    }

    private var codeCard: some View {
        VStack(spacing: SongbirdSpacing.s) {
            Text("SIX-DIGIT CODE")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondaryText)
                .accessibilityHidden(true)
            TextField("", text: $typed)
                // An iPad's number pad floats over the sheet: it hid the title and what to do, and its white digits
                // were hard to read. The keyboard with the digits in its top row stays below.
                .keyboardType(isPadDevice ? .numbersAndPunctuation : .numberPad)
                .textContentType(.oneTimeCode)
                .autocorrectionDisabled()
                .focused($isFocused)
                .multilineTextAlignment(.center)
                .font(.system(size: fittedCodeSize, weight: .bold, design: .monospaced))
                .background {
                    // Drawn behind the field: as the field's own prompt, VoiceOver would read it as a code.
                    if typed.isEmpty {
                        Text(verbatim: String(repeating: "0", count: QuickConnectCode.length))
                            .font(.system(size: fittedCodeSize, weight: .bold, design: .monospaced))
                            .fixedSize()
                            .opacity(0.18)
                            .accessibilityHidden(true)
                    }
                }
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    fieldWidth = $0
                }
                .accessibilityLabel("Six-digit code")
                .speechSpellsOutCharacters()
                .onChange(of: typed) { before, _ in tidy(before) }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(SongbirdColor.destructiveOnTint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SongbirdSpacing.l)
        .padding(.vertical, 26)
        .settingsSurface(cornerRadius: SongbirdRadius.cardLarge)
        .wholeBoxStartsTyping { isFocused = true }
    }

    private var approvedCard: some View {
        VStack(spacing: SongbirdSpacing.s) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: markSize))
                .foregroundStyle(SongbirdColor.accent)
                .accessibilityHidden(true)
            Text("Device Approved")
                .font(.title2.bold())
                .fixedSize(horizontal: false, vertical: true)
            Text("The other device is signing in as \(userName).")
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SongbirdSpacing.l)
        .padding(.vertical, 26)
        .settingsSurface(cornerRadius: SongbirdRadius.cardLarge)
        .accessibilityElement(children: .combine)
        .accessibilityFocused($successIsFocused)
        // The button VoiceOver was on is gone, so it goes to what happened instead of the top of the page.
        .task { successIsFocused = true }
    }

    /// The page's one button: Approve, and Done once that is done.
    @ViewBuilder
    private var button: some View {
        if isApproved {
            Button {
                dismiss()
            } label: {
                Text("Done").fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.songbirdPrimary)
        } else {
            Button(action: send) {
                if sentCode == nil {
                    Text("Approve").fixedSize(horizontal: false, vertical: true)
                } else {
                    LoadingDots(size: .small, color: SongbirdColor.onAccent)
                }
            }
            .buttonStyle(.songbirdPrimary)
            .disabled(sentCode != nil || !QuickConnectCode.isComplete(typed))
            .opacity(QuickConnectCode.isComplete(typed) ? 1 : 0.45)
            .accessibilityLabel("Approve")
            .accessibilityValue(sentCode == nil ? "" : String(localized: "Approving…"))
        }
    }

    /// The button stays at the bottom while the page is read, except where it would take the room the words need.
    private var keepsButtonInReach: Bool { !dynamicTypeSize.isAccessibilitySize && !isPhoneLandscape }

    /// The code's size at the listener's text size, or the largest at which every digit and the cursor fit the card.
    private var fittedCodeSize: CGFloat {
        guard fieldWidth > 0 else { return codeSize }
        // A digit of the system's monospaced font is 0.62 of its size wide.
        return min(codeSize, fieldWidth / (CGFloat(QuickConnectCode.length) + 0.5) / 0.62)
    }

    /// Leaves only a code's digits in the field, and takes the reason of the last failure away once they change.
    private func tidy(_ before: String) {
        let code = sentCode ?? QuickConnectCode.cleaned(typed)
        if typed != code { typed = code }
        if code != QuickConnectCode.cleaned(before) { failure = nil }
    }

    private func send() {
        guard sentCode == nil, QuickConnectCode.isComplete(typed) else { return }
        let code = typed
        sentCode = code
        failure = nil
        Task {
            defer { sentCode = nil }
            do {
                try await approve(code)
                withAnimation(reduceMotion ? nil : .smooth) { isApproved = true }
            } catch {
                let message = error.localizedDescription
                failure = message
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
    }
}

#if DEBUG
/// `fixture-approve-device`: the page as it opens, without a server. `:code` has a code ready to approve, `:wrong`,
/// `:off`, `:refused` and `:offline` have one that failed, and `:done` is what follows an approval. Approve takes a
/// second, and only 123456 is a code there.
struct ApproveDeviceFixtureScreen: View {
    let query: String

    var body: some View {
        Color(.systemBackground)
            .ignoresSafeArea()
            .sheet(isPresented: .constant(true)) {
                ApproveDeviceSheet(
                    userName: "musicfan", code: query.isEmpty ? "" : query == "wrong" ? "654321" : "123456",
                    failure: failure, isApproved: query == "done"
                ) { code in
                    try await Task.sleep(for: .seconds(1))
                    if code != "123456" { throw QuickConnectApprovalError.wrongCode }
                }
            }
    }

    private var failure: QuickConnectApprovalError? {
        switch query {
        case "wrong": .wrongCode
        case "off": .turnedOff
        case "refused": .accountRefused
        case "offline": .unreachable
        default: nil
        }
    }
}
#endif

#Preview("Approve a device") {
    ApproveDeviceSheet(userName: "musicfan") { _ in }
}

#Preview("Approve a device · Wrong code · Accessibility") {
    ApproveDeviceSheet(userName: "musicfan", code: "654321", failure: .wrongCode) { _ in }
        .dynamicTypeSize(.accessibility5)
}

#Preview("Approve a device · Approved") {
    ApproveDeviceSheet(userName: "musicfan", code: "123456", isApproved: true) { _ in }
}
