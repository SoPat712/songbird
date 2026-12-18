import DesignSystem
import Observation
import ServerKit
import SongbirdModels
import SwiftUI

/// Adds selected songs to a recent playlist, checking for existing entries before writing.
struct AddToPlaylistSheet: View {
    let songs: [LibraryTrack]
    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model = AddToPlaylistModel()
    @State private var showsNewPlaylist = false
    @State private var name = ""

    init(songs: [LibraryTrack]) {
        self.songs = songs
    }

    var body: some View {
        let source = accounts.currentLibrarySource
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 0) {
                    SelectedPlaylistSongsCard(songs: songs)
                        .padding(.top, 10)
                        .padding(.bottom, 8)

                    Button {
                        name = ""
                        showsNewPlaylist = true
                    } label: {
                        NewPlaylistRow(size: 48)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isSaving || songs.isEmpty || accounts.currentMusicConnection == nil)
                    .accessibilityLabel("New Playlist")

                    Text("RECENT")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 14)
                        .padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)

                    let slots = PlaceholderRevealTiming.standard.slots(for: model.playlists.prefix(12).map(\.id))
                    PlaceholderReveal(isPlaceholder: model.isLoading && !model.hasSnapshot) {
                        LazyVStack(spacing: 0) {
                            ForEach(model.playlists) { playlist in
                                Button {
                                    Task { @MainActor in
                                        if let addedTo = await model.add(songs, to: playlist) {
                                            guard source == accounts.currentLibrarySource else { return }
                                            dismiss()
                                            PlaylistConfirmation.show(String(localized: "Added to \(addedTo)"))
                                        }
                                    }
                                } label: {
                                    PlaylistSummaryRow(
                                        summary: playlist,
                                        subtitle: model.alreadyContains(songs, playlistID: playlist.id)
                                            ? (songs.count == 1
                                                ? String(localized: "Already has this song")
                                                : String(localized: "Already has these songs"))
                                            : PlaylistFormatting.songs(playlist.songCount),
                                        showsChevron: false,
                                        isAdded: model.alreadyContains(songs, playlistID: playlist.id)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(
                                    model.isSaving || songs.isEmpty
                                        || model.alreadyContains(songs, playlistID: playlist.id)
                                )
                                .accessibilityLabel(
                                    "\(playlist.name), \(model.alreadyContains(songs, playlistID: playlist.id) ? (songs.count == 1 ? String(localized: "Already has this song") : String(localized: "Already has these songs")) : PlaylistFormatting.songs(playlist.songCount))"
                                )
                                .revealSlot(slots[playlist.id])
                            }
                        }
                        if model.hasLoadError {
                            Button("Try Again") {
                                Task {
                                    await model.load(
                                        connection: accounts.currentMusicConnection, accountID: source.accountID)
                                }
                            }
                            .frame(minHeight: 44)
                            .accessibilityLabel("Try loading recent playlists again")
                            .revealSlot(0)
                            .transition(.opacity)
                        }
                    } placeholder: {
                        ShimmerSkeleton(count: 4, showsTitle: false, artworkSize: 48, rowVerticalPadding: 8)
                            .accessibilityLabel("Loading recent playlists")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
        }
        .phoneLandscapeReadingWidth()
        .background(Color(.systemBackground))
        .tint(SongbirdColor.accent)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(22)
        .alert("New Playlist", isPresented: $showsNewPlaylist) {
            TextField("Name", text: $name)
                .textInputAutocapitalization(.words)
                .accessibilityLabel("Playlist name")
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                Task { @MainActor in
                    if let addedTo = await model.create(named: name, songs: songs) {
                        guard source == accounts.currentLibrarySource else { return }
                        dismiss()
                        PlaylistConfirmation.show(String(localized: "Added to \(addedTo)"))
                    }
                }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert(
            "Couldn't update playlist",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? String(localized: "Please try again."))
        }
        .task(id: source) {
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled else { return }
            await model.load(connection: accounts.currentMusicConnection, accountID: source.accountID)
        }
        .onChange(of: accounts.currentAccountId) {
            model.clear()
            dismiss()
        }
    }

    private var header: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 0))
        // A sheet to pick from: its name in the middle and the one ✕ at the right (`SheetCloseButton`).
        return layout {
            if !dynamicTypeSize.isAccessibilitySize {
                Color.clear.frame(width: 44, height: 1).accessibilityHidden(true)
            }
            Text("Add to Playlist")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            SheetCloseButton(spokenLabel: String(localized: "Cancel adding to playlist")) { dismiss() }
        }
        // Where the ✕ sits on every other sheet: 16 points from the top and the side (it was 12, so 4 off).
        .padding(.top, 16)
        .padding(.horizontal, 16)
    }
}

private struct SelectedPlaylistSongsCard: View {
    let songs: [LibraryTrack]
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImage(url: songs.first?.track.artworkURL, cornerRadius: SongbirdRadius.coverRow)
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(
                        songs.count == 1
                            ? MediaTitleFormatting.song(songs.first?.track.title)
                            : PlaylistFormatting.songs(songs.count)
                    )
                    .font(.system(size: titleSize, weight: .semibold))
                    if songs.count == 1, songs.first?.isExplicit == true { ExplicitBadge() }
                }
                Text(
                    songs.count == 1
                        ? MediaTitleFormatting.artist(songs.first?.track.artist) : String(localized: "Selected songs")
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.control))
        .accessibilityElement(children: .combine)
    }
}

/// Adds songs to a playlist without repeating ones it already has; the sheet and Siri share it.
@MainActor
enum PlaylistAdditions {
    /// The requested songs the playlist already has, and the rest in request order.
    static func check(
        _ songIDs: [String], in playlistID: String, library: any MusicLibraryClient
    ) async throws -> (existing: Set<String>, missing: [String]) {
        let membership = try await library.playlistMembership(of: songIDs, inPlaylist: playlistID)
        var seen = membership
        return (membership, songIDs.filter { seen.insert($0).inserted })
    }

    /// Appends the missing songs and marks the playlist changed, so its screen reloads when shown.
    static func write(_ missing: [String], to playlistID: String, library: any MusicLibraryClient) async throws {
        try await library.add(missing, toPlaylist: playlistID)
        PlaylistChanges.record(playlistID)
    }
}

@MainActor
@Observable
private final class AddToPlaylistModel {
    private(set) var playlists: [PlaylistSummary] = []
    private(set) var isLoading = true
    private(set) var hasLoadError = false
    private(set) var hasSnapshot = false
    private(set) var isSaving = false
    var errorMessage: String?
    private var members: [String: Set<String>] = [:]
    private var library: (any MusicLibraryClient)?
    private var generation = UUID()
    private var cacheAccountID: UUID?

    func clear() {
        generation = UUID()
        playlists = []
        hasSnapshot = false
        members = [:]
        library = nil
        isSaving = false
        errorMessage = nil
    }

    func load(connection: MusicAccountConnection?, accountID: UUID?) async {
        if cacheAccountID != accountID { clear() } else { generation = UUID() }
        cacheAccountID = accountID
        let request = generation
        library = connection.map { $0.musicLibrary }
        isLoading = true
        hasLoadError = false
        defer { if generation == request { isLoading = false } }
        if !hasSnapshot,
            let cached = await ScreenResponseCache.load([PlaylistSummary].self, accountID: accountID, key: "playlists")
        {
            guard generation == request, !Task.isCancelled else { return }
            apply(cached)
            hasSnapshot = true
        }
        guard generation == request, !Task.isCancelled else { return }
        guard let library else {
            hasLoadError = !hasSnapshot
            return
        }
        do {
            // Every playlist but hidden ones: the music library filter doesn't apply here.
            let loaded = try await library.playlistsForAdding()
            try Task.checkCancellation()
            guard generation == request else { return }
            apply(loaded)
            hasSnapshot = true
            // With every music library it's the list Library shows too.
            guard connection?.musicLibraryIds.isEmpty == true else { return }
            await ScreenResponseCache.save(loaded, accountID: accountID, key: "playlists")
            SiriVocabulary.playlistsLoaded(loaded, accountID: accountID)
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            hasLoadError = true
        }
    }

    private func apply(_ summaries: [PlaylistSummary]) {
        let sorted = summaries.sorted {
            if $0.dateCreated != $1.dateCreated {
                return ($0.dateCreated ?? .distantPast) > ($1.dateCreated ?? .distantPast)
            }
            return $0.id < $1.id
        }
        if playlists != sorted { playlists = sorted }
    }

    func alreadyContains(_ songs: [LibraryTrack], playlistID: String) -> Bool {
        guard !songs.isEmpty, let ids = members[playlistID] else { return false }
        return Set(songs.map(\.id)).isSubset(of: ids)
    }

    func add(_ songs: [LibraryTrack], to playlist: PlaylistSummary) async -> String? {
        guard !isSaving, !songs.isEmpty, let library else { return nil }
        let request = generation
        isSaving = true
        defer { if generation == request { isSaving = false } }
        do {
            let (membership, missing) = try await PlaylistAdditions.check(
                songs.map(\.id), in: playlist.id, library: library)
            try Task.checkCancellation()
            guard generation == request else { return nil }
            members[playlist.id] = membership
            guard !missing.isEmpty else { return nil }
            try await PlaylistAdditions.write(missing, to: playlist.id, library: library)
            guard generation == request else { return nil }
            members[playlist.id] = membership.union(missing)
            return playlist.name
        } catch {
            guard generation == request, !Task.isCancelled else { return nil }
            errorMessage = String(localized: "The songs couldn't be added. Please try again.")
            return nil
        }
    }

    func create(named name: String, songs: [LibraryTrack]) async -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSaving, !name.isEmpty, !songs.isEmpty, let library else { return nil }
        let request = generation
        isSaving = true
        defer { if generation == request { isSaving = false } }
        do {
            var seen: Set<String> = []
            let ids = songs.map(\.id).filter { seen.insert($0).inserted }
            let playlist = try await library.createPlaylist(named: name, itemIds: ids)
            guard generation == request else { return nil }
            return playlist.name
        } catch {
            guard generation == request, !Task.isCancelled else { return nil }
            errorMessage = String(localized: "The playlist couldn't be created. Please try again.")
            return nil
        }
    }
}

#Preview("Selected song") {
    SelectedPlaylistSongsCard(songs: [
        LibraryTrack(
            track: PlayableTrack(id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
            isExplicit: true
        )
    ])
    .padding(16)
}
