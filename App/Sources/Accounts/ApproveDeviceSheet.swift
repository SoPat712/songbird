import DesignSystem
import ServerKit
import SwiftUI
import UIKit

/// Quick Connect's sign on every page that offers it. Jellyfin's own is a phone with a lock.
enum QuickConnectSign {
    static let symbol = "lock.iphone"
}

/// Signs in another device by the Quick Connect code it shows, opened from the current account's page. It is the other
/// side of `QuickConnectView`, where Songbird is the one that shows a code.
///
/// The code goes out as soon as it is whole, typed or pasted. Approve is there to send the same one again, after the
/// server couldn't be reached.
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
    @FocusState private var isFocused: Bool
    @AccessibilityFocusState(for: .voiceOver) private var successIsFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var digitSize: CGFloat = 34
    @ScaledMetric(relativeTo: .title) private var signSize: CGFloat = 26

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
                VStack(spacing: SongbirdSpacing.l) {
                    heading
                    if !isApproved {
                        VStack(spacing: SongbirdSpacing.s) {
                            codeField
                            if let failure { failureText(failure) }
                            pasteButton
                        }
                        Label(
                            "Only approve a code from your own device. It gets into your account without a password.",
                            systemImage: "hand.raised"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if !keepsButtonInReach, !hasButtonOnTop { button }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, SongbirdSpacing.page)
                .padding(.bottom, SongbirdSpacing.xl)
            }
            // Above the number pad, which has no key of its own to send the code with. A bar, so that words which scroll
            // under the button fade out there instead of being cut off.
            .safeAreaBar(edge: .bottom, spacing: 0) {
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .toolbar(removing: hasButtonOnTop ? nil : .title)
            .toolbar {
                if !isApproved {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(sentCode != nil)
                    }
                    if hasButtonOnTop {
                        ToolbarItem(placement: .confirmationAction) {
                            if sentCode == nil {
                                Button {
                                    send(typed)
                                } label: {
                                    BarButtonLabel("Approve")
                                }
                                .disabled(!QuickConnectCode.isComplete(typed))
                            } else {
                                LoadingDots(size: .small)
                                    .accessibilityLabel("Approving…")
                            }
                        }
                    }
                }
            }
            .tint(SongbirdColor.accent)
        }
        // A sheet of its own: the account sheet's background, which its pages show through to, isn't behind it.
        .settingsSheetTheme()
        .padSheetShape(.fitted(about: 520))
        .interactiveDismissDisabled(sentCode != nil)
        .sensoryFeedback(.success, trigger: isApproved)
        .onAppear { isFocused = !isApproved }
    }

    /// The sign, what the page is for and what to do; once the code is approved, that it is.
    private var heading: some View {
        VStack(spacing: SongbirdSpacing.s) {
            if !hasButtonOnTop {
                Image(systemName: isApproved ? "checkmark" : QuickConnectSign.symbol)
                    .font(.system(size: signSize, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(SongbirdColor.onAccent)
                    .frame(width: signSize * 2.2, height: signSize * 2.2)
                    .background(SongbirdColor.accent, in: .circle)
                    .padding(.bottom, SongbirdSpacing.xs)
                    .accessibilityHidden(true)
                Text(isApproved ? "Device Approved" : "Quick Connect")
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($successIsFocused)
            }
            Text(
                isApproved
                    ? "The other device is signing in as \(userName)."
                    : "Enter the code another device shows to sign it in as \(userName)."
            )
            .foregroundStyle(.secondaryText)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        // The button VoiceOver was on is gone, so it goes to what happened instead of the top of the page.
        .onChange(of: isApproved) { if isApproved { successIsFocused = true } }
    }

    /// A pane for each digit with a wider gap in the middle, as the device that shows the code has them. They are one
    /// text field, whose own words and cursor can't be seen.
    private var codeField: some View {
        let digits = Array(typed)
        return HStack(spacing: 7) {
            ForEach(0..<QuickConnectCode.length, id: \.self) { place in
                let isNext = isFocused && sentCode == nil && place == min(digits.count, QuickConnectCode.length - 1)
                Text(verbatim: place < digits.count ? String(digits[place]) : " ")
                    .font(.system(size: digitSize, weight: .bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .padding(.horizontal, SongbirdSpacing.xs)
                    .frame(maxWidth: .infinity, minHeight: 62)
                    .settingsSurface(cornerRadius: 13, usesGlass: false)
                    .overlay {
                        RoundedRectangle(cornerRadius: 13)
                            .strokeBorder(.white.opacity(isNext ? 0.9 : 0), lineWidth: 1.5)
                    }
                    .padding(.leading, place * 2 == QuickConnectCode.length ? 10 : 0)
            }
        }
        .frame(maxWidth: 354)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: digits.count)
        .accessibilityHidden(true)
        .overlay {
            TextField("", text: $typed)
                // An iPad's number pad floats over the sheet: it hid the title and what to do, and its white digits
                // were hard to read. The keyboard with the digits in its top row stays below.
                .keyboardType(isPadDevice ? .numbersAndPunctuation : .numberPad)
                .textContentType(.oneTimeCode)
                .autocorrectionDisabled()
                .focused($isFocused)
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
                .accessibilityLabel("Six-digit code")
                .speechSpellsOutCharacters()
                .onChange(of: typed) { before, _ in tidy(before) }
        }
        .wholeBoxStartsTyping { isFocused = true }
    }

    private func failureText(_ failure: String) -> some View {
        Label(failure, systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline)
            .foregroundStyle(SongbirdColor.destructiveOnTint)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The system's own button: it reads the clipboard at the tap, without a question. It makes way once the code is
    /// whole. After one that failed it is there for another.
    private var pasteButton: some View {
        PasteButton(payloadType: String.self) { texts in
            Task { @MainActor in paste(texts.first ?? "") }
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
        .tint(SongbirdColor.accent)
        .opacity(canPaste ? 1 : 0)
        .disabled(!canPaste)
        .accessibilityHidden(!canPaste)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: canPaste)
    }

    private var canPaste: Bool { sentCode == nil && (failure != nil || !QuickConnectCode.isComplete(typed)) }

    private func paste(_ text: String) {
        guard sentCode == nil else { return }
        let code = QuickConnectCode.cleaned(text)
        guard QuickConnectCode.isComplete(code) else {
            let message = String(localized: "There's no six-digit code in what you copied.")
            failure = message
            UIAccessibility.post(notification: .announcement, argument: message)
            return
        }
        failure = nil
        // The one that failed, once more: the field doesn't change, so it has to be sent from here.
        if typed == code { send(code) } else { typed = code }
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
            Button {
                send(typed)
            } label: {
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

    /// With the phone on its side the number pad leaves room for little more than the code: the page's name and Approve
    /// are in the top bar there, and the sign is left out. Without the code there is room for all of it again.
    private var hasButtonOnTop: Bool { isPhoneLandscape && !isApproved }

    /// Leaves only a code's digits in the field, takes the reason of the last failure away once they change, and sends
    /// the code when the last one is in.
    private func tidy(_ before: String) {
        let code = sentCode ?? QuickConnectCode.cleaned(typed)
        if typed != code { typed = code }
        if code != QuickConnectCode.cleaned(before) { failure = nil }
        if QuickConnectCode.isCompleted(by: code, after: before) { send(code) }
    }

    private func send(_ code: String) {
        guard sentCode == nil, QuickConnectCode.isComplete(code) else { return }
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
