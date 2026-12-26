import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// Which music libraries the account's lists come from, and the playlists hidden from them.
struct MusicLibrarySettingsView: View {
    let libraries: [MusicLibrary]
    @Environment(AccountManager.self) private var accounts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each tap shows at once and saves in order, so quick taps build on each other rather than on a save
    /// still under way.
    @State private var draft: MusicLibraryDraft?
    @State private var pendingSave: Task<Void, Never>?
    @State private var saveFailed = false

    var body: some View {
        let account = accounts.currentAccount
        let saved = account?.musicLibraries ?? []
        let chosen = draft.flatMap { $0.accountID == account?.id ? $0.libraries : nil } ?? saved
        let supportsFolders = accounts.musicFeatures.showsMusicFolders
        let listed = supportsFolders ? MusicLibraryChoices.libraries(libraries, keeping: saved) : []
        MusicLibrarySettingsContent(
            libraries: listed, selection: supportsFolders ? chosen : [],
            serverKeepsChoice: account.map { accounts.serverKeepsMusicLibraries(for: $0.id) } ?? false,
            hiddenPlaylists: accounts.hiddenPlaylists.playlists(for: account?.id),
            unhide: { playlist in
                guard let accountId = account?.id else { return }
                withAnimation(reduceMotion ? nil : SongbirdMotion.large) {
                    accounts.hiddenPlaylists.unhide(playlist.id, for: accountId)
                }
            }
        ) { library in
            guard supportsFolders, let accountId = account?.id else { return }
            let choice = MusicLibraryChoices.choosing(library, in: chosen, listed: listed)
            let saving = MusicLibraryDraft(accountID: accountId, libraries: choice)
            draft = saving
            let previous = pendingSave
            pendingSave = Task {
                await previous?.value
                do {
                    try await accounts.chooseMusicLibraries(choice, for: accountId)
                } catch {
                    // The page goes back to the saved choice; done silently, that looks as if the tap didn't register.
                    if draft == saving { saveFailed = true }
                }
                if draft == saving { draft = nil }
            }
        }
        // Only saving on the phone can fail here; a choice the server didn't get is sent again later.
        .alert("Couldn't change the library", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again in a moment.")
        }
        // Another app may have changed the choice allstarr keeps.
        .task(id: account?.id) {
            guard let accountId = account?.id else { return }
            await accounts.syncMusicLibraries(for: accountId)
        }
    }
}

private struct MusicLibraryDraft: Equatable {
    let accountID: UUID
    let libraries: [MusicLibrary]
}

private struct MusicLibrarySettingsContent: View {
    let libraries: [MusicLibrary]
    let selection: [MusicLibrary]
    var serverKeepsChoice = false
    var hiddenPlaylists: [PlaylistSummary] = []
    var unhide: (PlaylistSummary) -> Void = { _ in }
    let choose: (MusicLibrary?) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                BrowseContentTitle(title: String(localized: "Library"))
                // A server with one music library has nothing to choose; the page is here for hidden playlists.
                if libraries.count > 1 || !selection.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsCard {
                            row(nil)
                            ForEach(libraries) { library in
                                SettingsDivider()
                                row(library)
                            }
                        }
                        Text(MusicLibraryChoices.footnote(selection, serverKeeps: serverKeepsChoice))
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 16)
                    }
                }
                if !hiddenPlaylists.isEmpty {
                    SettingsSection(
                        title: String(localized: "Hidden playlists"),
                        footer: String(localized: "Hidden on this \(ThisDevice.name) only. Search still finds them.")
                    ) {
                        ForEach(Array(hiddenPlaylists.enumerated()), id: \.element.id) { index, playlist in
                            if index > 0 { SettingsDivider() }
                            hiddenRow(playlist)
                        }
                    }
                    .transition(.opacity)
                } else if libraries.count <= 1, selection.isEmpty {
                    // Unhiding the last playlist would leave the page blank.
                    SettingsCard {
                        SettingsValueRow(title: String(localized: "No hidden playlists"), value: "")
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .padReadingWidth()
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Library")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private func row(_ library: MusicLibrary?) -> some View {
        let isSelected = library.map { library in selection.contains { $0.id == library.id } } ?? selection.isEmpty
        let name = library?.name ?? MusicLibraryChoices.name([])
        return Button {
            choose(library)
        } label: {
            HStack(spacing: 12) {
                SettingsRowText(text: name)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SongbirdColor.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func hiddenRow(_ playlist: PlaylistSummary) -> some View {
        HStack(spacing: 12) {
            SettingsRowText(text: playlist.name)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Unhide") { unhide(playlist) }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SongbirdColor.accent)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Unhide \(playlist.name)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 46)
    }
}

/// Asks once which music should Songbird show: "All music libraries", preselected, or any of them.
struct MusicLibraryChoiceSheet: View {
    let libraries: [MusicLibrary]
    let choose: ([MusicLibrary]) -> Void
    @State private var selection: [MusicLibrary] = []
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Held at the lower edge the button covered a good part of the large words.
        let buttonFollowsContent = dynamicTypeSize.isAccessibilitySize
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Which music should Songbird show?")
                    .font(.title.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("You can see more than one music library on this server. You can change this later in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                VStack(spacing: 10) {
                    choice(nil)
                    ForEach(libraries) { choice($0) }
                }
                .padding(.top, 22)
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 16)
            .phoneLandscapeReadingWidth()
            if buttonFollowsContent { continueButton }
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            if !buttonFollowsContent { continueButton }
        }
        .reportsSheetHeight()
        .sheetShape(phone: [.large], pad: .fitted(about: 460))
    }

    private var continueButton: some View {
        Button {
            choose(selection)
        } label: {
            Text("Continue")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .tint(SongbirdColor.accent)
        .foregroundStyle(SongbirdColor.onAccent)
        .padButtonWidth()
        .padding(.horizontal, 24)
        .padding(.bottom, ThisDevice.isPad ? 24 : 8)
        .phoneLandscapeReadingWidth()
    }

    private func choice(_ library: MusicLibrary?) -> some View {
        let isSelected = library.map { library in selection.contains { $0.id == library.id } } ?? selection.isEmpty
        let name = library?.name ?? MusicLibraryChoices.name([])
        return Button {
            selection = MusicLibraryChoices.choosing(library, in: selection, listed: libraries)
        } label: {
            HStack(spacing: 14) {
                Text(name)
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(isSelected ? SongbirdColor.accent : .secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background {
            RoundedRectangle(cornerRadius: SongbirdRadius.card)
                .fill(isSelected ? SongbirdColor.accent.opacity(0.1) : Color.primary.opacity(0.045))
                .overlay {
                    RoundedRectangle(cornerRadius: SongbirdRadius.card)
                        .strokeBorder(isSelected ? SongbirdColor.accent : .clear, lineWidth: 1.5)
                }
        }
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview("Library") {
    NavigationStack {
        MusicLibrarySettingsContent(
            libraries: MusicLibraryPreview.libraries,
            selection: [MusicLibraryPreview.libraries[0], MusicLibraryPreview.libraries[2]]
        ) { _ in }
    }
}

#Preview("Which music") {
    Color.clear.sheet(isPresented: .constant(true)) {
        MusicLibraryChoiceSheet(libraries: MusicLibraryPreview.libraries) { _ in }
    }
}

private enum MusicLibraryPreview {
    static let libraries = [
        MusicLibrary(id: "music", name: "Music"),
        MusicLibrary(id: "family", name: "Family music"),
        MusicLibrary(id: "audiobooks", name: "Audiobooks"),
    ]
}
