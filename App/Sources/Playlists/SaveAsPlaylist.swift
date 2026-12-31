import Observation
import ServerKit
import SongbirdModels
import SwiftUI

/// Songs on a page that are to become a playlist of their own, and the name it is offered under.
@MainActor
@Observable
final class SaveAsPlaylist {
    /// Whether the name is being asked for.
    var isAsking = false
    var name = ""
    fileprivate var isSaving = false
    @ObservationIgnored fileprivate private(set) var songIDs: [String] = []

    /// Nothing while the last one is still being saved.
    func ask(for name: String, songs: [LibraryTrack]) {
        guard !isSaving, !songs.isEmpty else { return }
        self.name = name
        songIDs = songs.map(\.id)
        isAsking = true
    }
}

/// Asks for the name, makes the playlist and says so.
struct SaveAsPlaylistPrompt: ViewModifier {
    @Bindable var saving: SaveAsPlaylist
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var showsError = false

    func body(content: Content) -> some View {
        content
            .alert("New Playlist", isPresented: $saving.isAsking) {
                TextField("Name", text: $saving.name)
                    .textInputAutocapitalization(.words)
                    .accessibilityLabel("Playlist name")
                Button("Cancel", role: .cancel) {}
                Button("Create") { create() }
                    .disabled(trimmedName.isEmpty)
            }
            .alert("Couldn't create playlist", isPresented: $showsError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Try again.")
            }
    }

    private var trimmedName: String { saving.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func create() {
        guard let accounts, let connection = accounts.currentMusicConnection, !saving.isSaving else { return }
        let (name, songIDs, accountID) = (trimmedName, saving.songIDs, accounts.currentAccountId)
        saving.isSaving = true
        Task {
            defer { saving.isSaving = false }
            do {
                let library = connection.musicLibrary
                let known = (try? await library.playlistsForAdding()).map { Set($0.map(\.id)) }
                let playlist = try await PlaylistAdditions.create(
                    named: name, songIDs: songIDs, accountID: accountID, known: known, library: library)
                guard accountID == accounts.currentAccountId else { return }
                if let notice = PlaylistMarks.notice(for: [playlist]) { PlaylistConfirmation.show(notice) }
            } catch {
                guard accountID == accounts.currentAccountId else { return }
                showsError = true
            }
        }
    }
}
