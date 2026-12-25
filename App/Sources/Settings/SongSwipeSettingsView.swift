import DesignSystem
import ServerKit
import SwiftUI

/// Settings › Swipe actions: which pills a swipe on a song shows on each side, and in what order.
/// A sample song at the top swipes with the choices as they are made.
struct SongSwipeSettingsView: View {
    static var title: String { String(localized: "Swipe actions") }

    /// Without an account (a preview) every action counts as offered.
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var store = SongSwipeSettingsStore.shared

    var body: some View {
        let settings = store.settings
        ScrollView {
            VStack(spacing: 18) {
                BrowseContentTitle(title: Self.title)
                sample(settings)
                SettingsColumns {
                    section(.leading, settings: settings)
                } second: {
                    section(.trailing, settings: settings)
                }
                if settings != .standard { resetButton }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .animation(reduceMotion ? nil : SongbirdMotion.small, value: settings)
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle(Self.title)
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    /// A stand-in song that swipes like a real row. Its pills do nothing.
    private func sample(_ settings: SongSwipeSettings) -> some View {
        SettingsSection(
            title: String(localized: "Try it"),
            footer: String(localized: "Swipe the song either way. Nothing here plays or changes your music.")
        ) {
            SongSwipeSampleRow()
                .songRowSwipe(leading: Self.pills(settings.leading), trailing: Self.pills(settings.trailing))
        }
    }

    private func section(_ side: SongSwipeSettings.Side, settings: SongSwipeSettings) -> some View {
        let actions = settings[side]
        let addable = settings.unused.filter { isOffered($0) }
        let canAdd = settings.canAdd(to: side)
        return SettingsSection(title: Self.sideTitle(side), footer: Self.footer(side, isFull: !canAdd)) {
            if actions.isEmpty {
                SettingsRowText(text: String(localized: "No actions"))
                    .foregroundStyle(.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 46)
            }
            ForEach(Array(actions.enumerated()), id: \.element) { index, action in
                if index > 0 { SettingsDivider() }
                SongSwipeActionRow(
                    action: action, isFirst: index == 0,
                    note: isOffered(action) ? nil : String(localized: "Not on this server"),
                    replacements: addable,
                    canMoveUp: index > 0, canMoveDown: index < actions.count - 1,
                    move: { steps in store.update { $0.move(action, by: steps) } },
                    replace: { other in store.update { $0.replace(action, with: other) } },
                    remove: { store.update { $0.remove(action) } }
                )
            }
            if canAdd, !addable.isEmpty {
                SettingsDivider()
                addMenu(side, actions: addable)
            }
        }
    }

    /// The actions on neither side that this server offers.
    private func addMenu(_ side: SongSwipeSettings.Side, actions: [SongSwipeAction]) -> some View {
        Menu {
            ForEach(actions) { action in
                Button {
                    store.update { _ = $0.add(action, to: side) }
                } label: {
                    Label {
                        Text(action.title)
                    } icon: {
                        Image(systemName: action.symbol)
                            .accessibilityHidden(true)
                    }
                }
            }
        } label: {
            HStack(spacing: 12) {
                SettingsSymbol(name: "plus")
                SettingsRowText(text: String(localized: "Add an Action"))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white.dimmed(0.35))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .accessibilityLabel(
            side == .leading
                ? String(localized: "Add an action to the swipe right")
                : String(localized: "Add an action to the swipe left"))
    }

    private var resetButton: some View {
        SettingsCard {
            Button {
                store.reset()
            } label: {
                SettingsRowText(text: String(localized: "Reset Swipe Actions"))
                    .foregroundStyle(SongbirdColor.accent)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reset Swipe Actions")
            .accessibilityHint(
                "Puts back Play Last and Play Next on one side, Add to Library and Download on the other.")
        }
    }

    /// Whether the signed-in server has the action at all; one it lacks stays saved for a server that has it, but
    /// isn't offered to add.
    private func isOffered(_ action: SongSwipeAction) -> Bool {
        guard let accounts else { return true }
        switch action {
        case .addToLibrary:
            return LibraryAdditionPresentation.isAvailable(
                isAllstarr: accounts.currentMusicConnection?.isAllstarr == true,
                capabilities: accounts.currentCapabilities
            )
        case .addToPlaylist:
            return accounts.musicFeatures.showsPlaylistEditing
        case .startRadio:
            return accounts.musicFeatures.showsRadio
        case .playLast, .playNext, .favorite, .goToAlbum, .goToArtist, .download, .songDetails:
            return true
        }
    }

    private static func pills(_ actions: [SongSwipeAction]) -> [SongRowSwipeButton] {
        actions.map { SongRowSwipeButton($0) {} }
    }

    private static func sideTitle(_ side: SongSwipeSettings.Side) -> String {
        switch side {
        case .leading: String(localized: "Swipe right")
        case .trailing: String(localized: "Swipe left")
        }
    }

    private static func footer(_ side: SongSwipeSettings.Side, isFull: Bool) -> String {
        let shown =
            switch side {
            case .leading:
                String(localized: "Shown when you swipe a song to the right. A long swipe does the first one.")
            case .trailing:
                String(localized: "Shown when you swipe a song to the left. A long swipe does the first one.")
            }
        return isFull ? shown + " " + String(localized: "Two is the most a side holds.") : shown
    }
}

/// One chosen action: its pill in small, its name, and buttons to move it up or down its side or take it off.
private struct SongSwipeActionRow: View {
    let action: SongSwipeAction
    /// The side's first action: the one at the screen's edge, which a long swipe runs.
    let isFirst: Bool
    /// Why the action won't show on this server's songs, if it won't.
    let note: String?
    /// The actions on neither side, any of which can take this one's place.
    let replacements: [SongSwipeAction]
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: @MainActor (Int) -> Void
    let replace: @MainActor (SongSwipeAction) -> Void
    let remove: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 4) {
            // The name is a menu of the other actions, so one can be swapped for another without taking it off
            // first.
            Menu {
                ForEach(replacements) { other in
                    Button {
                        replace(other)
                    } label: {
                        Label {
                            Text(other.title)
                        } icon: {
                            Image(systemName: other.symbol)
                                .accessibilityHidden(true)
                        }
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    SongSwipeActionGlyph(action: action, isFirst: isFirst)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6) {
                            SettingsRowText(text: action.title)
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.leading)
                            // The name itself opens the menu; at accessibility sizes the little arrows took the room
                            // a two-word name needed and pushed it onto two lines.
                            if !replacements.isEmpty, !dynamicTypeSize.isAccessibilitySize {
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.white.dimmed(0.45))
                                    .accessibilityHidden(true)
                            }
                        }
                        if let note {
                            Text(note)
                                .font(.footnote)
                                .foregroundStyle(.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .disabled(replacements.isEmpty)
            .accessibilityLabel(action.title)
            .accessibilityHint(replacements.isEmpty ? "" : String(localized: "Chooses another action for this place"))
            iconButton(
                "chevron.up", label: String(localized: "Move \(action.title) up"), isEnabled: canMoveUp
            ) { move(-1) }
            iconButton(
                "chevron.down", label: String(localized: "Move \(action.title) down"), isEnabled: canMoveDown
            ) { move(1) }
            iconButton("minus.circle.fill", label: String(localized: "Remove \(action.title)")) { remove() }
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 2)
        .frame(minHeight: 46)
    }

    private func iconButton(
        _ symbol: String, label: String, isEnabled: Bool = true, perform: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(isEnabled ? 0.6 : 0.2))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }
}

/// The action's pill as a song row draws it: the side's first in the accent, the others quiet.
private struct SongSwipeActionGlyph: View {
    let action: SongSwipeAction
    let isFirst: Bool

    var body: some View {
        Image(systemName: action.symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isFirst ? SongbirdColor.onAccent : SongbirdColor.accent)
            .frame(width: 40, height: 30)
            .background(isFirst ? SongbirdColor.accent : Color.white.opacity(0.14), in: .capsule)
            .accessibilityHidden(true)
    }
}

/// The stand-in song: the parts of a song row with filler words, and no menu or playback behind it.
private struct SongSwipeSampleRow: View {
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: SongbirdRadius.coverRow)
                .fill(.white.opacity(0.14))
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "music.note")
                        .foregroundStyle(Color.white.dimmed(0.6))
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Song title")
                    .font(.system(size: titleSize, weight: .medium))
                Text("Artist · 3:21")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(.secondaryText)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .frame(minHeight: 60)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Swipe left or right to see the actions")
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        SongSwipeSettingsView()
    }
}
#endif
