import DesignSystem
import Player
import SwiftUI

private struct SettingsThemeIsSharedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside the account sheet, which draws one song background behind every Settings page.
    fileprivate var settingsThemeIsShared: Bool {
        get { self[SettingsThemeIsSharedKey.self] }
        set { self[SettingsThemeIsSharedKey.self] = newValue }
    }
}

private struct SettingsTheme: ViewModifier {
    var isSheet = false
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.settingsThemeIsShared) private var isShared

    func body(content: Content) -> some View {
        if isShared && !isSheet {
            // The sheet's background shows through, so a push doesn't restart its motion.
            content.containerBackground(.clear, for: .navigation)
        } else {
            content
                .modifier(
                    SongTintedTheme(
                        artworkURL: player?.currentTrack?.artworkURL,
                        fallbackPalette: SongTintedTheme.songbirdPalette,
                        isPlaying: player?.isPlaying ?? true,
                        usesPresentationBackground: isSheet,
                        controlTint: SongbirdColor.accent,
                        // Less than this falls under a contrast of 4.5 on the cards.
                        secondaryOpacity: 0.7, tertiaryOpacity: 0.35
                    )
                )
                .environment(\.settingsThemeIsShared, isSheet)
        }
    }
}

/// The words of a button in the top bar of a page in its own colors. The system draws those the same whether the button
/// can be used or not, since the page sets their color.
struct BarButtonLabel: View {
    let title: LocalizedStringKey
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View { Text(title).opacity(isEnabled ? 1 : 0.4) }
}

private struct SettingsSurface: ViewModifier {
    var cornerRadius: CGFloat
    var usesGlass: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.allstarrSheetPalette) private var palette

    func body(content: Content) -> some View {
        if reduceTransparency || !usesGlass {
            content
                .background(
                    reduceTransparency ? palette.background : Color.white.opacity(0.07),
                    in: .rect(cornerRadius: cornerRadius)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                }
        } else {
            content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        }
    }
}

extension View {
    func settingsTheme() -> some View {
        modifier(SettingsTheme())
    }

    /// The Settings look for a whole sheet: its pages share one background instead of drawing their own.
    func settingsSheetTheme() -> some View {
        modifier(SettingsTheme(isSheet: true))
    }

    func settingsSurface(cornerRadius: CGFloat = SongbirdRadius.card, usesGlass: Bool = true) -> some View {
        modifier(SettingsSurface(cornerRadius: cornerRadius, usesGlass: usesGlass))
    }
}

/// A row of a card that opens a menu. The system turns the glass a menu's label stands on into the menu, and for a label
/// as wide as the card that was the whole card: it went away while the menu was open. The label ends where the row's
/// own margins begin, and the row looks the same.
struct SettingsRowMenu<Content: View, Label: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let label: Label
    private let margin: CGFloat = 14

    var body: some View {
        Menu {
            content
        } label: {
            label.padding(.horizontal, -margin)
        }
        .padding(.horizontal, margin)
    }
}

struct SettingsCard<Content: View>: View {
    var cornerRadius: CGFloat = SongbirdRadius.card
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .settingsSurface(cornerRadius: cornerRadius)
    }
}

struct SettingsSection<Content: View>: View {
    /// Nil on a page that holds one group, whose own title already names it.
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .padding(.leading, 16)
                    .accessibilityAddTraits(.isHeader)
            }
            SettingsCard { content }
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            }
        }
    }
}

private struct SettingsColumnsFit: ViewModifier {
    @Binding var fit: Bool

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: Bool.self) { geometry in
                geometry.size.width >= SheetLayout.twoColumnWidth
            } action: { isWide in
                if ThisDevice.isPad, fit != isWide { fit = isWide }
            }
    }
}

extension View {
    /// Keeps `fit` at whether two columns of cards have room side by side. Only an iPad's sheet is that wide.
    func settingsColumnsFit(_ fit: Binding<Bool>) -> some View {
        modifier(SettingsColumnsFit(fit: fit))
    }
}

/// Two halves of a settings page: side by side where an iPad's sheet has the room, one under the other elsewhere.
struct SettingsColumns<First: View, Second: View>: View {
    @ViewBuilder let first: First
    @ViewBuilder let second: Second
    @State private var fit = ThisDevice.isPad
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout =
            fit && !dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 18))
        layout {
            VStack(spacing: 18) { first }
            VStack(spacing: 18) { second }
        }
        .settingsColumnsFit($fit)
    }
}

struct SettingsRowText: View {
    let text: String
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 16

    var body: some View {
        Text(text)
            .font(.system(size: fontSize))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            // The enclosing card supplies glass; a second layer uses a light fill.
            .settingsSurface(cornerRadius: SongbirdRadius.card, usesGlass: false)
            .accessibilityHidden(true)
    }
}

struct SettingsSegmentedPicker<Selection: Hashable, Choices: View>: View {
    let title: String
    @Binding var selection: Selection
    @ViewBuilder var choices: Choices
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // Segments don't fit at accessibility sizes. An inline picker outside a list draws as a wheel in a
                // tall empty box, so this is a menu naming the choice; the section's title says what it chooses.
                Picker(title, selection: $selection) { choices }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Picker(title, selection: $selection) { choices }
                    .pickerStyle(.segmented)
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .accessibilityLabel(title)
    }
}

struct SettingsValueRow: View {
    let title: String
    let value: String
    var showsDisclosure = false
    /// The row opens a menu of choices where it stands: a small arrow down after the value, where a row that
    /// opens a page has an arrow right at its end.
    var opensMenu = false
    var symbol: String? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                SettingsSymbol(name: symbol)
            }
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                SettingsRowText(text: title)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if opensMenu {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.white.dimmed(0.35))
                            .accessibilityHidden(true)
                    }
                }
            }
            if showsDisclosure {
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
}

extension SongbirdColor {
    /// The words of a row that removes something, on a card tinted by the song. The system's red is dark enough to
    /// sink into the middle-bright tints; this lighter one keeps about twice its contrast there.
    static let destructiveOnTint = Color(red: 1, green: 0.71, blue: 0.67)
}

/// A row that removes something: its words in red at the
/// row's left, and always a question before it acts. It stands in a card with other rows, or in a `SettingsCard`
/// of its own.
struct SettingsDestructiveRow: View {
    let title: String
    /// What it frees or removes, at the row's end.
    var value = ""
    /// The question asked first, such as "Remove all downloads?".
    let question: String
    /// What goes and what stays, under the question.
    var message: String?
    var isDisabled = false
    var spokenLabel: String?
    let action: @MainActor () -> Void
    @State private var asks = false

    var body: some View {
        Button(role: .destructive) {
            asks = true
        } label: {
            HStack(spacing: 12) {
                SettingsRowText(text: title)
                    .foregroundStyle(SongbirdColor.destructiveOnTint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !value.isEmpty {
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityLabel(spokenLabel ?? title)
        .confirmationDialog(question, isPresented: $asks, titleVisibility: .visible) {
            Button(title, role: .destructive, action: action)
            Button("Cancel", role: .cancel) {}
        } message: {
            if let message { Text(message) }
        }
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(.white.opacity(0.14))
            .frame(height: 0.5)
            .accessibilityHidden(true)
    }
}
