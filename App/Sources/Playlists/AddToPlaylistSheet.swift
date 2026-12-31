import DesignSystem
import Observation
import ServerKit
import SongbirdModels
import SwiftUI

/// Adds songs to one playlist or several, leaving out what each has already.
///
/// A tap on a playlist adds to it and closes the sheet: most songs go into one, and that takes no second tap. The
/// circle at a row's end marks it instead; from then on a tap anywhere marks more, and Add sends to all of them.
struct AddToPlaylistSheet: View {
    let songs: [LibraryTrack]
    let style: SongDetailsStyle
    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @State private var model = AddToPlaylistModel()
    @State private var showsNewPlaylist = false
    @State private var name = ""

    init(songs: [LibraryTrack], style: SongDetailsStyle = .app) {
        self.songs = songs
        self.style = style
    }

    var body: some View {
        let source = accounts.currentLibrarySource
        VStack(spacing: 0) {
            AddToPlaylistHeader(
                marked: model.isMarking ? model.marks.marked.count : 0, isSaving: model.isSaving, style: style
            ) {
                Task { if await model.addToMarked(songs) { finish(for: source) } }
            } close: {
                // Some may have the songs by now, after a failure or beside a new playlist.
                finish(for: source)
            }
            ScrollView {
                VStack(spacing: 0) {
                    SelectedPlaylistSongsCard(songs: songs, fill: cardFill)
                        .padding(.top, 10)
                        .padding(.bottom, 8)

                    Button {
                        name = ""
                        showsNewPlaylist = true
                    } label: {
                        NewPlaylistRow(size: 48, fill: cardFill)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isSaving || songs.isEmpty || accounts.currentMusicConnection == nil)
                    .accessibilityLabel("New Playlist")

                    if model.isLoading || !model.playlists.isEmpty {
                        Text("RECENT")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 14)
                            .padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                    }

                    let slots = PlaceholderRevealTiming.standard.slots(for: model.playlists.prefix(12).map(\.id))
                    PlaceholderReveal(isPlaceholder: model.isLoading && !model.hasSnapshot) {
                        LazyVStack(spacing: 0) {
                            ForEach(model.playlists) { playlist in
                                let isAdded = model.alreadyContains(songs, playlistID: playlist.id)
                                AddToPlaylistRow(
                                    playlist: playlist, subtitle: subtitle(of: playlist, isAdded: isAdded),
                                    home: home(of: playlist), isAdded: isAdded,
                                    isMarked: model.marks.isMarked(playlist.id), isMarking: model.isMarking,
                                    mark: { model.marks.toggle(playlist) },
                                    add: {
                                        Task { if await model.add(songs, to: playlist) { finish(for: source) } }
                                    }
                                )
                                .disabled(model.isSaving || songs.isEmpty)
                                .revealSlot(slots[playlist.id])
                                .onAppear { model.comesIntoView(playlist.id) }
                                .onDisappear { model.leavesView(playlist.id) }
                            }
                        }
                        if model.hasLoadError {
                            InlineLoadError(
                                message: String(localized: "Couldn't load playlists"),
                                spokenRetryLabel: String(localized: "Try loading playlists again")
                            ) {
                                await model.load(
                                    connection: accounts.currentMusicConnection, accountID: source.accountID)
                            }
                            .frame(maxWidth: .infinity)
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
        .modifier(AddToPlaylistTheme(style: style, artworkURL: songs.first?.track.artworkURL))
        .additionNoticeInSheet()
        .sheetShape(phone: [.large], cornerRadius: 22, pad: .form)
        .alert("New Playlist", isPresented: $showsNewPlaylist) {
            TextField("Name", text: $name)
                .textInputAutocapitalization(.words)
                .accessibilityLabel("Playlist name")
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                Task { if await model.create(named: name, songs: songs) { finish(for: source) } }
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
            Text(model.errorMessage ?? String(localized: "Try again."))
        }
        .task(id: source) {
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled else { return }
            await model.load(connection: accounts.currentMusicConnection, accountID: source.accountID)
        }
        // Once for the saved list, which is there at once, and again for what the server's own answer adds to it.
        .task(id: model.playlists.map(\.id)) {
            await model.findHolders(
                of: songs,
                service: accounts.currentMusicConnection?.jellyfin.map {
                    AllstarrService(connection: $0, capabilities: accounts.currentCapabilities)
                })
        }
        .onChange(of: accounts.currentAccountId) {
            model.clear()
            dismiss()
        }
    }

    private var cardFill: Color {
        style == .nowPlaying ? .white.opacity(0.1) : Color(.secondarySystemBackground)
    }

    private func finish(for source: LibrarySourceID) {
        guard source.accountID == accounts.currentAccountId else { return }
        dismiss()
        if let notice = PlaylistMarks.notice(for: model.marks.added) { PlaylistConfirmation.show(notice) }
    }

    private func subtitle(of playlist: PlaylistSummary, isAdded: Bool) -> String {
        guard isAdded else { return PlaylistFormatting.songs(playlist.songCount) }
        return songs.count == 1
            ? String(localized: "Already has this song") : String(localized: "Already has these songs")
    }

    /// allstarr for a playlist it brings in and keeps in step, the media server for one that is only there. Without
    /// allstarr every playlist is the server's, and no row needs to say so.
    private func home(of playlist: PlaylistSummary) -> AllstarrProvider? {
        guard let capabilities = accounts.currentCapabilities else { return nil }
        return playlist.isKeptByAllstarr
            ? DetailServicesRow.serviceProvider(id: "allstarr", name: "allstarr") : capabilities.library?.provider
    }
}

/// Over the player the sheet takes the song's colors, as the others there do.
struct AddToPlaylistTheme: ViewModifier {
    let style: SongDetailsStyle
    let artworkURL: URL?

    func body(content: Content) -> some View {
        switch style {
        case .nowPlaying: content.allstarrSheetTheme(artworkURL: artworkURL)
        case .app: content.background(Color(.systemBackground)).tint(SongbirdColor.accent)
        }
    }
}

/// The sheet's name with the one ✕ at the right while there is only a playlist to pick (`SheetCloseButton`). Once some
/// are marked there is something to send: Cancel stands at the left and Add at the right.
struct AddToPlaylistHeader: View {
    /// How many playlists are marked.
    let marked: Int
    let isSaving: Bool
    var style: SongDetailsStyle = .app
    let add: @MainActor () -> Void
    let close: @MainActor () -> Void
    @Environment(\.allstarrSheetPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: marked > 0 ? SongbirdSpacing.s : 0) {
                    title
                    if marked > 0 {
                        cancelButton
                        addButton
                    } else {
                        closeButton
                    }
                }
            } else {
                HStack(spacing: SongbirdSpacing.s) {
                    if marked > 0 {
                        cancelButton
                    } else {
                        Color.clear.frame(width: 44, height: 1).accessibilityHidden(true)
                    }
                    title
                    if marked > 0 { addButton } else { closeButton }
                }
            }
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: marked)
        // Where the ✕ sits on every other sheet: 16 points from the top and the side (it was 12, so 4 off).
        .padding(.top, 16)
        .padding(.horizontal, 16)
    }

    private var addFill: Color { style == .nowPlaying ? palette.primaryText : SongbirdColor.accent }
    private var onAddFill: Color { style == .nowPlaying ? palette.background : SongbirdColor.onAccent }

    private var title: some View {
        Text("Add to Playlist")
            .font(.headline)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var closeButton: some View {
        SheetCloseButton(spokenLabel: String(localized: "Cancel adding to playlist"), close: close)
    }

    private var cancelButton: some View {
        Button(action: close) {
            Text("Cancel").modifier(AddToPlaylistHeaderButton())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("Cancel adding to playlist")
    }

    private var addButton: some View {
        Button(action: add) {
            Text("Add \(marked)")
                .contentTransition(reduceMotion ? .identity : .numericText(value: Double(marked)))
                .fontWeight(.semibold)
                .opacity(isSaving ? 0 : 1)
                .overlay {
                    if isSaving { LoadingDots(size: .small, color: onAddFill) }
                }
                .foregroundStyle(onAddFill)
                .modifier(AddToPlaylistHeaderButton())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(addFill).interactive(), in: .capsule)
        .disabled(isSaving)
        .accessibilityLabel("Add to \(PlaylistFormatting.playlists(marked))")
    }
}

private struct AddToPlaylistHeaderButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(minWidth: 72, minHeight: 44)
            .contentShape(.capsule)
    }
}

/// A playlist to add to: the row adds and closes, the circle at its end marks it. While some are marked, both mark.
struct AddToPlaylistRow: View {
    let playlist: PlaylistSummary
    let subtitle: String
    let home: AllstarrProvider?
    /// It has the songs already.
    let isAdded: Bool
    let isMarked: Bool
    let isMarking: Bool
    let mark: @MainActor () -> Void
    let add: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            nameButton
            if isAdded { addedMark } else { markButton }
        }
        .sensoryFeedback(.selection, trigger: isMarked)
    }

    private var nameButton: some View {
        Button {
            if isMarking { mark() } else { add() }
        } label: {
            PlaylistSummaryRow(summary: playlist, subtitle: subtitle, showsChevron: false, home: home)
        }
        .buttonStyle(.plain)
        .disabled(isAdded)
        .accessibilityLabel([playlist.name, subtitle, home?.name].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(isMarked ? .isSelected : [])
    }

    private var addedMark: some View {
        Image(systemName: "checkmark")
            .font(.title3.weight(.semibold))
            .foregroundStyle(.tint)
            .frame(width: 44, height: 44)
            .reachesIntoMargin()
            .accessibilityHidden(true)
            .transition(.opacity)
    }

    private var markButton: some View {
        Button(action: mark) {
            Image(systemName: isMarked ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(isMarked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .reachesIntoMargin()
        .accessibilityLabel("Select \(playlist.name)")
        .accessibilityAddTraits(isMarked ? .isSelected : [])
        .accessibilityHint(isMarked ? "Removes it from the selection" : "Adds it to the selection")
    }
}

struct SelectedPlaylistSongsCard: View {
    let songs: [LibraryTrack]
    var fill = Color(.secondarySystemBackground)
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
        .background(fill, in: .rect(cornerRadius: SongbirdRadius.control))
        .accessibilityElement(children: .combine)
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
    let marks = PlaylistMarks()
    /// A tap on one playlist is under way. It is marked meanwhile, but there is nothing more to choose.
    private var addsToOne = false
    var isMarking: Bool { !marks.isEmpty && !addsToOne }
    /// The chosen songs each playlist was found to hold.
    private var members: [String: Set<String>] = [:]
    /// allstarr is asked song by song; for a long selection the answer would come too late to be of use.
    private static let mostSongsAsked = 5
    /// A longer playlist isn't read ahead of a tap, page after page; the tap finds out.
    private static let longestRead = 2_000
    /// The rows on screen: only their playlists are read for the songs.
    @ObservationIgnored private var inView: Set<String> = []
    @ObservationIgnored private var asked: AsyncStream<String>.Continuation?
    private var library: (any MusicLibraryClient)?
    private var generation = UUID()
    private var loadRequest = UUID()
    private var cacheAccountID: UUID?

    func clear() {
        generation = UUID()
        loadRequest = UUID()
        playlists = []
        hasSnapshot = false
        members = [:]
        library = nil
        isSaving = false
        errorMessage = nil
        marks.clear()
    }

    func load(connection: MusicAccountConnection?, accountID: UUID?) async {
        if cacheAccountID != accountID { clear() }
        cacheAccountID = accountID
        // Apart from the saves: a new address for the same account loads the list again while a save goes on, and that
        // save never gave the rows back.
        let request = UUID()
        loadRequest = request
        library = connection.map { $0.musicLibrary }
        isLoading = true
        hasLoadError = false
        defer { if loadRequest == request { isLoading = false } }
        if !hasSnapshot,
            let cached = await ScreenResponseCache.load([PlaylistSummary].self, accountID: accountID, key: "playlists")
        {
            guard loadRequest == request, !Task.isCancelled else { return }
            apply(cached)
            hasSnapshot = true
        }
        guard loadRequest == request, !Task.isCancelled else { return }
        guard let library else {
            hasLoadError = !hasSnapshot
            return
        }
        do {
            // Every playlist but hidden ones: the music library filter doesn't apply here.
            let loaded = try await library.playlistsForAdding()
            try Task.checkCancellation()
            guard loadRequest == request else { return }
            apply(loaded)
            hasSnapshot = true
            // With every music library it's the list Library shows too.
            guard connection?.musicLibraryIds.isEmpty == true else { return }
            await ScreenResponseCache.save(loaded, accountID: accountID, key: "playlists")
            SiriVocabulary.playlistsLoaded(loaded, accountID: accountID)
        } catch {
            guard loadRequest == request, !Task.isCancelled else { return }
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

    func comesIntoView(_ playlistID: String) {
        inView.insert(playlistID)
        asked?.yield(playlistID)
    }

    func leavesView(_ playlistID: String) { inView.remove(playlistID) }

    /// Finds the playlists that hold the songs already, so their rows say so before one is tapped. allstarr answers
    /// for all of its own at once; the others are read as their rows come into view, a few at a time: with a hundred
    /// playlists every one of them was read each time the sheet opened.
    func findHolders(of songs: [LibraryTrack], service: AllstarrService?) async {
        guard let library, !songs.isEmpty else { return }
        let request = generation
        let ids = songs.map(\.id)
        var waiting = playlists.filter { $0.songCount > 0 && members[$0.id] == nil }
        if waiting.contains(where: \.isKeptByAllstarr), let service, service.answersAppearances,
            songs.count <= Self.mostSongsAsked
        {
            var hasAnswered = true
            for id in ids {
                guard let appearances = try? await service.appearances(of: id) else {
                    hasAnswered = false
                    break
                }
                guard generation == request, !Task.isCancelled else { return }
                withAnimation(.snappy) {
                    for playlist in appearances.compactMap(\.playlistId) { members[playlist, default: []].insert(id) }
                }
            }
            if hasAnswered { waiting.removeAll(where: \.isKeptByAllstarr) }
        }
        let readable = waiting.filter { $0.songCount <= Self.longestRead }.map(\.id)
        let (rows, asked) = AsyncStream<String>.makeStream()
        self.asked = asked
        for id in readable where inView.contains(id) { asked.yield(id) }
        var left = Set(readable)
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            for await id in rows {
                if running == 3 {
                    await group.next()
                    running -= 1
                }
                // Scrolled past meanwhile, it is read when it comes back.
                guard generation == request, !Task.isCancelled else { return group.cancelAll() }
                guard inView.contains(id), left.remove(id) != nil else { continue }
                running += 1
                group.addTask {
                    guard let found = try? await library.playlistMembership(of: ids, inPlaylist: id) else { return }
                    await self.note(found, in: id, request: request)
                }
            }
        }
    }

    private func note(_ found: Set<String>, in playlistID: String, request: UUID) {
        guard generation == request, !Task.isCancelled else { return }
        // A song added meanwhile is in the list as well.
        withAnimation(.snappy) { members[playlistID, default: []].formUnion(found) }
    }

    /// True once the songs are in the playlist and the sheet can close. When that fails, the playlist stays marked, so
    /// Add tries it again.
    func add(_ songs: [LibraryTrack], to playlist: PlaylistSummary) async -> Bool {
        guard !isSaving, marks.isEmpty else { return false }
        addsToOne = true
        defer { addsToOne = false }
        marks.toggle(playlist)
        return await addToMarked(songs)
    }

    /// True once none is left marked and at least one playlist got the songs.
    func addToMarked(_ songs: [LibraryTrack]) async -> Bool {
        guard !isSaving, !marks.isEmpty, !songs.isEmpty, let library else { return false }
        let request = generation
        isSaving = true
        defer { if generation == request { isSaving = false } }
        await marks.addToAll { [weak self] in
            await self?.addMissing(songs, to: $0, library: library, request: request)
        }
        guard generation == request, !Task.isCancelled else { return false }
        errorMessage = PlaylistMarks.failure(for: marks.failed)
        return marks.isEmpty && !marks.added.isEmpty
    }

    private func addMissing(
        _ songs: [LibraryTrack], to playlist: PlaylistSummary, library: any MusicLibraryClient, request: UUID
    ) async -> PlaylistMarks.Outcome? {
        do {
            let (membership, missing) = try await PlaylistAdditions.check(
                songs.map(\.id), in: playlist.id, library: library)
            try Task.checkCancellation()
            guard generation == request else { return nil }
            members[playlist.id] = membership
            guard !missing.isEmpty else { return .nothingToAdd }
            try await PlaylistAdditions.write(missing, to: playlist.id, library: library)
            guard generation == request else { return nil }
            members[playlist.id] = membership.union(missing)
            return .added
        } catch {
            return generation == request && !Task.isCancelled ? .failed : nil
        }
    }

    /// True once the playlist is there with the songs and none is left marked. Those marked before still wait for Add.
    func create(named name: String, songs: [LibraryTrack]) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSaving, !name.isEmpty, !songs.isEmpty, let library else { return false }
        let request = generation
        isSaving = true
        defer { if generation == request { isSaving = false } }
        do {
            var seen: Set<String> = []
            let ids = songs.map(\.id).filter { seen.insert($0).inserted }
            // Only a list read from the server just now tells a playlist this makes from one that was there.
            let known = isLoading || hasLoadError ? nil : Set(playlists.map(\.id))
            let result = try await PlaylistCreation.shared.create(
                named: name, accountID: cacheAccountID, known: known,
                list: { try await library.playlistsForAdding() },
                make: { try await library.createPlaylist(named: name, itemIds: ids) })
            if result.wasFound {
                let (_, missing) = try await PlaylistAdditions.check(ids, in: result.playlist.id, library: library)
                if !missing.isEmpty {
                    try await PlaylistAdditions.write(missing, to: result.playlist.id, library: library)
                }
            }
            PlaylistListChanges.shared.changed()
            guard generation == request else { return false }
            members[result.playlist.id] = Set(ids)
            if !playlists.contains(where: { $0.id == result.playlist.id }) { playlists.insert(result.playlist, at: 0) }
            marks.unmark(result.playlist.id)
            marks.noteAdded(result.playlist)
            return marks.isEmpty
        } catch {
            guard generation == request, !Task.isCancelled else { return false }
            errorMessage = String(localized: "The playlist couldn't be created. Try again.")
            return false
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
