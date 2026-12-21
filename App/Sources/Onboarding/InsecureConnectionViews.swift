import DesignSystem
import SwiftUI
import UIKit

enum InsecureConnectionStyle {
    static let red = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 1, green: 0.41, blue: 0.38, alpha: 1)
                : UIColor(red: 0xD7 / 255, green: 0, blue: 0x15 / 255, alpha: 1)
        })
    static let background = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.systemRed.withAlphaComponent(0.12)
                : UIColor(red: 1, green: 0xF1 / 255, blue: 0xF0 / 255, alpha: 1)
        })
    static let border = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.systemRed.withAlphaComponent(0.3)
                : UIColor(red: 1, green: 0xD0 / 255, blue: 0xCB / 255, alpha: 1)
        })
    static let badgeBackground = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.systemRed.withAlphaComponent(0.18)
                : UIColor(red: 1, green: 0xE4 / 255, blue: 0xE1 / 255, alpha: 1)
        })
}

struct InsecureAccountBadge: View {
    @ScaledMetric(relativeTo: .caption2) private var iconSize: CGFloat = 10

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "lock.open")
                .font(.system(size: iconSize, weight: .bold))
                .accessibilityHidden(true)
            Text("Not secure")
                .font(.caption2.bold())
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(InsecureConnectionStyle.red)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(InsecureConnectionStyle.badgeBackground, in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Not secure")
    }
}

struct InsecureAddressWarning: View {
    @ScaledMetric(relativeTo: .body) private var headingSize: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "lock.open")
                    .font(.title3)
                    .accessibilityHidden(true)
                Text("Not secure")
                    .font(.system(size: headingSize, weight: .bold))
            }
            .foregroundStyle(InsecureConnectionStyle.red)
            Text(
                "This address uses HTTP, not HTTPS. Your password and everything you play would travel unencrypted, so anyone between you and your server could read them."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(InsecureConnectionStyle.background, in: .rect(cornerRadius: SongbirdRadius.card))
        .overlay {
            RoundedRectangle(cornerRadius: SongbirdRadius.card).strokeBorder(InsecureConnectionStyle.border)
        }
        .accessibilityElement(children: .combine)
    }
}

struct InsecureSignInBanner: View {
    /// Only a server that has Quick Connect may be told about it.
    var offersQuickConnect = false
    @ScaledMetric(relativeTo: .subheadline) private var detailSize: CGFloat = 14

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.open")
                .font(.title3)
                .foregroundStyle(InsecureConnectionStyle.red)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Not secure")
                    .font(.subheadline.bold())
                    .foregroundStyle(InsecureConnectionStyle.red)
                Group {
                    if offersQuickConnect {
                        Text(
                            "Your password will be sent without encryption. Quick Connect signs you in without sending it."
                        )
                    } else {
                        Text("Your password will be sent without encryption.")
                    }
                }
                .font(.system(size: detailSize))
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(InsecureConnectionStyle.background, in: .rect(cornerRadius: SongbirdRadius.control))
        .overlay {
            RoundedRectangle(cornerRadius: SongbirdRadius.control).strokeBorder(InsecureConnectionStyle.border)
        }
        .accessibilityElement(children: .combine)
    }
}

struct InsecureConnectionConfirmation: View {
    let host: String
    let useHTTPS: () -> Void
    let connect: () -> Void

    @State private var understandsRisks = false
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 26
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var detailSize: CGFloat = 14

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(InsecureConnectionStyle.red)
                        .frame(width: 64, height: 64)
                        .background(InsecureConnectionStyle.badgeBackground, in: .circle)
                        .accessibilityHidden(true)
                    Text("Connect without encryption?")
                        .font(.system(size: titleSize, weight: .heavy))
                        .padding(.top, 16)
                    Text("\(host) isn't using HTTPS. If you connect anyway:")
                        .font(.system(size: bodySize))
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                    VStack(alignment: .leading, spacing: 16) {
                        risk(
                            String(localized: "Your password can be read"), symbol: "key.horizontal",
                            detail: String(
                                localized:
                                    "Anyone on the same Wi-Fi, or between you and your server, can see it when you sign in."
                            ))
                        risk(
                            String(localized: "So can what you play"), symbol: "eye",
                            detail: String(localized: "Songs, searches and lyrics travel as plain text."))
                        risk(
                            String(localized: "Replies can be changed"), symbol: "shield.slash",
                            detail: String(localized: "Someone in the middle could alter what Songbird receives."))
                    }
                    .padding(.top, 18)
                    Button {
                        understandsRisks.toggle()
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: understandsRisks ? "checkmark.square.fill" : "square")
                                .font(.title2)
                                .foregroundStyle(understandsRisks ? InsecureConnectionStyle.red : .secondary)
                                .accessibilityHidden(true)
                            Text(acknowledgement)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.control))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(acknowledgement)
                    .accessibilityValue(
                        understandsRisks ? String(localized: "Checked") : String(localized: "Unchecked")
                    )
                    .accessibilityAddTraits(understandsRisks ? .isSelected : [])
                    .padding(.top, 22)
                    Spacer(minLength: 24)
                    VStack(spacing: 10) {
                        Button("Use HTTPS Instead", action: useHTTPS)
                            .buttonStyle(.songbirdPrimary)
                            .accessibilityLabel("Use HTTPS Instead")
                        Button(action: connect) {
                            Text("Connect Anyway")
                                .font(.system(size: bodySize, weight: .semibold))
                                .foregroundStyle(InsecureConnectionStyle.red)
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .overlay { Capsule().strokeBorder(InsecureConnectionStyle.red, lineWidth: 1.5) }
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .opacity(understandsRisks ? 1 : 0.4)
                        .disabled(!understandsRisks)
                        .accessibilityLabel("Connect Anyway")
                    }
                }
                .frame(minHeight: max(0, geometry.size.height - 38), alignment: .topLeading)
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 16)
                .phoneLandscapeReadingWidth()
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(22)
    }

    private var acknowledgement: String {
        String(localized: "I understand the risks of connecting to \(host) without encryption.")
    }

    private func risk(_ title: String, symbol: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 24))
                .foregroundStyle(InsecureConnectionStyle.red)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: bodySize, weight: .bold))
                Text(detail)
                    .font(.system(size: detailSize))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview("Unencrypted connection") {
    InsecureConnectionConfirmation(host: "music.example.com", useHTTPS: {}, connect: {})
}

#Preview("Unencrypted connection · Accessibility") {
    InsecureConnectionConfirmation(host: "music.example.com", useHTTPS: {}, connect: {})
        .dynamicTypeSize(.accessibility5)
}
