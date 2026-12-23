import DesignSystem
import Intents
import SwiftUI
import UIKit

/// Siri needs the listener's permission before it can reach Songbird. Songbird asks only when this row
/// is tapped, never at launch; once answered, the row opens iOS Settings to change it.
struct SiriSettingsRow: View {
    @State private var status = INPreferences.siriAuthorizationStatus()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                SettingsSymbol(name: "mic")
                VStack(alignment: .leading, spacing: 2) {
                    SettingsRowText(text: String(localized: "Siri"))
                    Text("Ask Siri to play your music in Songbird")
                        .font(.footnote)
                        .foregroundStyle(Color.white.dimmed(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(Color.white.dimmed(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                if status != .restricted {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.dimmed(0.35))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(status == .restricted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Siri")
        .accessibilityValue(value)
        .accessibilityHint(hint)
        .accessibilityAddTraits(.isButton)
        // The answer can change in iOS Settings while Songbird is away.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { status = INPreferences.siriAuthorizationStatus() }
        }
    }

    private var value: String {
        switch status {
        case .authorized: String(localized: "On")
        case .denied: String(localized: "Off")
        case .restricted: String(localized: "Not allowed")
        default: String(localized: "Turn On")
        }
    }

    private var hint: String {
        switch status {
        case .notDetermined: String(localized: "Asks to let Siri play your music in Songbird.")
        case .restricted: String(localized: "Siri is restricted on this device.")
        default: String(localized: "Opens Songbird's settings in the Settings app.")
        }
    }

    private func tap() {
        switch status {
        case .notDetermined:
            Task {
                // Siri answers on its own queue, so the callback must not assume the main actor.
                status = await withCheckedContinuation { continuation in
                    INPreferences.requestSiriAuthorization { @Sendable answer in continuation.resume(returning: answer)
                    }
                }
            }
        case .restricted:
            break
        default:
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
    }
}
