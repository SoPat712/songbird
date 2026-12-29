import DesignSystem
import SongbirdModels
import SwiftUI

/// A server's certificate, laid out so the listener can compare its fingerprint with the server's own before
/// trusting it. Sign-in opens it when iOS doesn't trust what a server presents, as with a self-signed
/// certificate or one signed by a private authority, and the account page opens it from its Server Certificate
/// row.
///
/// Where it asks for trust it keeps Cancel at the left, and where it only shows what is trusted it has the one ✕.
/// The action is a row of its own under the certificate: its words don't fit a top bar.
struct CertificateSheet: View {
    enum Purpose {
        /// Sign-in met a certificate iOS doesn't trust: trust it for this server, or don't connect.
        case untrusted
        /// The certificate an account trusts, with the way to stop trusting it.
        case trusted
        /// The server presents another certificate than the one the account trusts. `certificate` is the new one.
        case changed
    }

    /// The host the certificate was presented by.
    let host: String
    let certificate: ServerCertificate
    let purpose: Purpose
    /// Trusts the certificate, or stops trusting it where the purpose is `.trusted`. A thrown error keeps the
    /// sheet open and says that nothing was saved.
    let act: @MainActor () async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isWorking = false
    @State private var failure: String?
    @State private var asksToStop = false

    var body: some View {
        NavigationStack {
            if purpose == .trusted {
                form.sheetCloseBar { dismiss() }
            } else {
                form.toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(isWorking)
                    }
                }
            }
        }
        .onboardingBarTint()
        .padSheetShape(.fitted(about: 460))
    }

    private var form: some View {
        Form {
            Section {
                if !certificate.subject.isEmpty {
                    LabeledContent("Issued To") { Text(certificate.subject).formTone(.explains) }
                }
                if let expires = certificate.expires {
                    LabeledContent("Expires") {
                        Text(expires.formatted(date: .abbreviated, time: .omitted)).formTone(.explains)
                    }
                }
                VStack(alignment: .leading, spacing: SongbirdSpacing.xs) {
                    Text("SHA-256 Fingerprint")
                    // Pairs of digits with spaces between wrap at any text size, and can be selected to copy.
                    Text(certificate.groupedFingerprint)
                        .font(.footnote.monospaced())
                        .formTone(.explains)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text(explanation)
                    .font(.subheadline)
                    .formTone(.explains)
                    .textCase(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .onboardingRows()
            Section {
                actionRow
                    .disabled(isWorking)
            } footer: {
                if let failure {
                    Text(failure)
                        .formTone(.warns)
                }
            }
            .onboardingRows()
        }
        .onboardingForm()
        .reportsSheetHeight()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var title: String {
        purpose == .untrusted ? String(localized: "Certificate Not Trusted") : String(localized: "Server Certificate")
    }

    private var explanation: String {
        switch purpose {
        case .untrusted:
            String(
                localized:
                    "Songbird can't confirm this is really \(host). If this is your own server and it uses a self-signed certificate, compare the fingerprint below with your server's before you trust it."
            )
        case .trusted:
            String(localized: "You chose to trust this certificate for \(host).")
        case .changed:
            String(
                localized:
                    "The certificate of \(host) is different from the one you trusted. If you changed it on your server, compare the fingerprint below with your server's before you trust the new one."
            )
        }
    }

    @ViewBuilder
    private var actionRow: some View {
        switch purpose {
        case .untrusted:
            actionButton(String(localized: "Trust This Certificate"), action: run)
                .formTone(.acts)
        case .changed:
            actionButton(String(localized: "Trust New Certificate"), action: run)
                .formTone(.acts)
        case .trusted:
            // A row that removes something is red and asks first.
            actionButton(String(localized: "Stop Trusting This Certificate"), role: .destructive) { asksToStop = true }
                .formTone(.warns)
                .confirmationDialog(
                    "Stop trusting this certificate?", isPresented: $asksToStop, titleVisibility: .visible
                ) {
                    Button("Stop Trusting This Certificate", role: .destructive, action: run)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Songbird won't connect to \(host) again until you sign in and trust its certificate.")
                }
        }
    }

    private func actionButton(
        _ title: String, role: ButtonRole? = nil, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            HStack(spacing: SongbirdSpacing.m) {
                Text(title)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isWorking {
                    LoadingDots(size: .small)
                        .accessibilityLabel("Saving")
                }
            }
        }
    }

    private func run() {
        guard !isWorking else { return }
        isWorking = true
        failure = nil
        Task {
            do {
                try await act()
                dismiss()
            } catch {
                failure = String(localized: "Couldn't save this change. Try again.")
                isWorking = false
            }
        }
    }
}

#Preview("Certificate · Not trusted") {
    CertificateSheet(
        host: "music.example.com",
        certificate: ServerCertificate(der: Data("preview".utf8), subject: "music.example.com", expires: .now),
        purpose: .untrusted
    ) {}
}

#Preview("Certificate · Trusted") {
    CertificateSheet(
        host: "music.example.com",
        certificate: ServerCertificate(der: Data("preview".utf8), subject: "music.example.com", expires: .now),
        purpose: .trusted
    ) {}
}

#Preview("Certificate · Changed · Accessibility") {
    CertificateSheet(
        host: "music.example.com",
        certificate: ServerCertificate(der: Data("preview".utf8), subject: "music.example.com", expires: .now),
        purpose: .changed
    ) {}
    .dynamicTypeSize(.accessibility5)
}
