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
                "This address uses HTTP, so your password and everything you play would travel unencrypted. Outside your home network, Songbird connects only with HTTPS."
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var detailSize: CGFloat = 14

    var body: some View {
        // Beside the lock large words had too little room and broke in the middle.
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        layout {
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

#Preview("Unencrypted address") {
    InsecureAddressWarning().padding()
}
