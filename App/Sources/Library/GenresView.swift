import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// Every genre in the library, A to Z, each opening its songs. Search keeps its own handful of genre chips; this
/// is the whole list, from Library.
struct GenresView: View {
    @Environment(AccountManager.self) private var accounts
    @State private var genres: [MusicGenre] = []
    @State private var loadedSource: LibrarySourceID?
    @State private var isLoading = true
    @State private var hasError = false

    var body: some View {
        let source = LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection)
        let isCurrent = loadedSource == source
        // Drawn like Library's other lists: the big title scrolls with the rows, and the bar's title shows once
        // it has gone.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                BrowseContentTitle(title: String(localized: "Genres"))
                    .padding(.horizontal, SongbirdSpacing.page)
                    .padding(.bottom, 8)
                if isCurrent {
                    ForEach(genres, id: \.self) { genre in
                        NavigationLink(value: AnyHashable(genre)) {
                            GenreRow(title: genre.title)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.bottom, 20)
            .phoneLandscapeReadingWidth()
        }
        .overlay {
            if !isCurrent || (isLoading && genres.isEmpty) {
                ProgressView()
            } else if hasError, genres.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't load genres", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Check your connection and try again.")
                } actions: {
                    Button("Try Again") { Task { await load(source) } }
                }
            } else if genres.isEmpty {
                ContentUnavailableView("No genres", systemImage: "guitars")
            }
        }
        .navigationTitle("Genres")
        .hiddenNavigationTitle()
        .refreshable { await load(source) }
        .task(id: source) { await load(source) }
        .tint(SongbirdColor.accent)
    }

    private func load(_ source: LibrarySourceID) async {
        isLoading = true
        hasError = false
        defer { if loadedSource == source { isLoading = false } }
        guard let connection = accounts.currentMusicConnection else {
            loadedSource = source
            hasError = true
            return
        }
        do {
            let names = try await connection.musicLibrary.musicGenres(matching: "", limit: 1_000)
            guard !Task.isCancelled else { return }
            // One row per name, however the server's libraries spell it twice.
            var seen: Set<String> = []
            genres = names.map(MusicGenre.init(name:))
                .filter { seen.insert($0.title.lowercased()).inserted }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            loadedSource = source
        } catch {
            guard !Task.isCancelled else { return }
            loadedSource = source
            hasError = true
        }
    }
}

/// One genre in the list: its name, a chevron, and a divider that starts at the name, as in Library's list.
private struct GenreRow: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 13)
            .padding(.trailing, SongbirdSpacing.page)
            Divider()
        }
        .padding(.leading, SongbirdSpacing.page)
        .contentShape(.rect)
    }
}
