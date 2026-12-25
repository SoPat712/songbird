import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Asks for a new playlist's name and creates it, for the Playlists page and the iPad's sidebar.
struct NewPlaylistPrompt: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var isCreating: Bool
    /// The ids of every playlist the server listed just now, nil when that isn't known. The server is asked then: only
    /// they tell a playlist this makes from one that was there.
    var known: @MainActor () -> Set<String>? = { nil }
    let onCreated: @MainActor (PlaylistSummary) -> Void
    @Environment(AccountManager.self) private var accounts
    @State private var downloads = DownloadManager.shared
    @State private var name = ""
    @State private var showsError = false

    func body(content: Content) -> some View {
        content
            .alert("New Playlist", isPresented: $isPresented) {
                TextField("Name", text: $name)
                    .textInputAutocapitalization(.words)
                    .accessibilityLabel("Playlist name")
                Button("Cancel", role: .cancel) { name = "" }
                Button("Create") { create() }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("Couldn't create playlist", isPresented: $showsError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Try again.")
            }
            .onChange(of: accounts.currentAccountId) {
                name = ""
                showsError = false
                isCreating = false
            }
    }

    private func create() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        name = ""
        guard !OfflinePages.isOffline(accounts: accounts, downloads: downloads),
            accounts.musicFeatures.showsPlaylistEditing, !isCreating, !trimmed.isEmpty,
            let connection = accounts.currentMusicConnection
        else { return }
        let accountID = accounts.currentAccountId
        isCreating = true
        Task { @MainActor in
            do {
                let library = connection.musicLibrary
                var before = known()
                if before == nil { before = (try? await library.playlists()).map { Set($0.map(\.id)) } }
                let playlist = try await PlaylistCreation.shared.create(
                    named: trimmed, accountID: accountID, known: before,
                    list: { try await library.playlists() },
                    make: { try await library.createPlaylist(named: trimmed, itemIds: []) }
                ).playlist
                guard accountID == accounts.currentAccountId else { return }
                isCreating = false
                onCreated(playlist)
            } catch {
                guard accountID == accounts.currentAccountId else { return }
                isCreating = false
                showsError = true
            }
        }
    }
}
