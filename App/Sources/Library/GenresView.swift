import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// Every genre in the library, A to Z, each opening its songs. Search keeps its own handful of genre chips; this
/// is the whole list, from Library.
struct GenresView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @State private var genres: [MusicGenre] = []
    @State private var loadedSource: LibrarySourceID?
    @State private var isLoading = true
    @State private var hasError = false

    var body: some View {
        let source = accounts.currentLibrarySource
        let isCurrent = loadedSource != nil && loadedSource?.accountID == source.accountID
        let shown = isCurrent ? genres : []
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                LibraryPageHeader(
                    title: String(localized: "Genres"),
                    count: isCurrent && !(shown.isEmpty && (isLoading || hasError)) ? shown.count : nil,
                    spokenCount: String(
                        AttributedString(localized: "^[\(shown.count) genre](inflect: true)").characters)
                )
                let margin = widePage == nil ? pageMargin : 0
                OpeningRows {
                    ForEach(shown, id: \.self) { genre in
                        NavigationLink(value: AnyHashable(genre)) {
                            GenreRow(title: genre.title, margin: margin)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, pageMargin - margin)
                if hasError, !shown.isEmpty {
                    InlineLoadError(
                        message: String(localized: "Couldn't load genres"),
                        spokenRetryLabel: String(localized: "Try loading genres again")
                    ) { await load(source) }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
            }
            .padding(.bottom, 20)
            .pageReadingWidth()
        }
        .overlay {
            if shown.isEmpty {
                if !isCurrent || isLoading {
                    LoadingDots().accessibilityLabel("Loading genres")
                } else if hasError {
                    PageLoadError(
                        title: String(localized: "Couldn't load genres"),
                        spokenRetryLabel: String(localized: "Try loading genres again")
                    ) { await load(source) }
                } else {
                    ContentUnavailableView("No genres yet", systemImage: "guitars")
                }
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle("Genres")
        .hiddenNavigationTitle()
        .refreshesItself { await load(source) }
        .task(id: source) { await load(source) }
        .tint(SongbirdColor.accent)
    }

    private func load(_ source: LibrarySourceID) async {
        isLoading = true
        hasError = false
        // Another account's genres never stand in for this one's.
        if loadedSource?.accountID != source.accountID { genres = [] }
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
    /// The page's margin, where the row reaches the page's edges; none in a wide page's columns.
    let margin: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                RowChevron()
            }
            .padding(.vertical, 13)
            .padding(.trailing, margin)
            Divider()
        }
        .padding(.leading, margin)
        .contentShape(.rect)
    }
}
