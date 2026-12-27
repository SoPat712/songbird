import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The album's sources, as the menu on the header's line of where the album is: the library's copy, shown now and
/// checked, and the same album on each of the listener's services it was recognized on. Picking one shows that
/// source's album in this page's place. Releases that may be other editions follow under their own heading, and last a
/// search for the album on every service.
struct AlbumVersionsMenu<Label: View>: View {
    let twins: AllstarrAlbumTwins
    /// How many songs the page shows now, for the checked library entry.
    var shownSongCount: Int? = nil
    /// On an allstarr server: allstarr's whole album, checked by default, and the media server's own songs.
    var libraryChoice: AlbumLibraryChoice? = nil
    /// The service whose album the page shows, when the library has no such album: the only source there is to name.
    var onlyService: AllstarrProvider? = nil
    /// What "Search for More" looks for, nil where the services can't be searched.
    var moreSearch: String? = nil
    /// Opens the comparison with the services' albums of this name, where the server takes answers about them.
    var reviewMatches: (@MainActor () -> Void)? = nil
    let open: @MainActor (AllstarrAlbumTwins.Twin) -> Void
    @ViewBuilder let label: () -> Label
    @Environment(AccountManager.self) private var accounts: AccountManager?

    /// Only albums whose page can open are offered.
    private var others: [AllstarrAlbumTwins.Twin] { twins.couldBe.filter { $0.pageID != nil } }
    /// A service's album comes from the server, so offline picking one left an empty page behind.
    private var isOffline: Bool { accounts.map { OfflinePages.isOffline(accounts: $0) } ?? false }

    private var libraryName: String {
        accounts?.currentCapabilities?.library?.provider.name ?? String(localized: "Your library")
    }

    private func isOnPage(_ twin: AllstarrAlbumTwins.Twin) -> Bool {
        twin.pageID != nil && twin.pageID == libraryChoice?.servicePageID
    }

    var body: some View {
        Menu {
            Section {
                if let onlyService {
                    shownSource(onlyService.name)
                } else if let libraryChoice, accounts?.currentMusicConnection?.isAllstarr == true {
                    let showsLibrary = libraryChoice.servicePageID == nil
                    Button {
                        libraryChoice.select(false)
                    } label: {
                        choiceTitle("allstarr", isShown: showsLibrary && !libraryChoice.showsLibraryOnly)
                        if let count = libraryChoice.wholeSongCount { Text(AlbumFormatting.songs(count)) }
                    }
                    // The media server's own songs, when allstarr's album has more of them.
                    if libraryChoice.offersLibraryOnly {
                        Button {
                            libraryChoice.select(true)
                        } label: {
                            choiceTitle(libraryName, isShown: showsLibrary && libraryChoice.showsLibraryOnly)
                            if let count = libraryChoice.librarySongCount { Text(AlbumFormatting.songs(count)) }
                        }
                    }
                } else {
                    shownSource(libraryName)
                }
                // Every service the album is on, in the listener's search order.
                ForEach(twins.serviceSources) { twin in
                    let isShown = isOnPage(twin)
                    Button {
                        if !isShown { open(twin) }
                    } label: {
                        choiceTitle(twin.provider?.name ?? String(localized: "Your service"), isShown: isShown)
                        if !twin.isAvailable {
                            Text("Not answering right now")
                        } else if let count = twin.songCount, count > 0 {
                            Text(AlbumFormatting.songs(count))
                        }
                    }
                    .disabled(!isShown && (!twin.isAvailable || isOffline))
                }
            }
            if !others.isEmpty {
                Section("Other Versions") {
                    ForEach(others) { twin in
                        let isShown = isOnPage(twin)
                        Button {
                            if !isShown { open(twin) }
                        } label: {
                            choiceTitle(MediaTitleFormatting.album(twin.title), isShown: isShown)
                            Text(details(of: twin))
                        }
                        .disabled(!isShown && isOffline)
                        .accessibilityHint(twin.reason ?? "")
                    }
                }
            }
            if moreSearch != nil || reviewMatches != nil {
                Section {
                    if let reviewMatches {
                        Button("Same Album?", systemImage: "arrow.left.arrow.right", action: reviewMatches)
                    }
                    if let moreSearch {
                        Button("Search for More", systemImage: "magnifyingglass") {
                            SearchHandoff.shared.open(moreSearch, filter: .albums)
                        }
                    }
                }
            }
        } label: {
            label()
                .contentShape(.rect)
        }
        .tint(nil)
        .accessibilityHint(String(localized: "Shows the album's sources"))
    }

    /// The one source the page can show, which it shows already.
    private func shownSource(_ name: String) -> some View {
        Button {
        } label: {
            SwiftUI.Label(name, systemImage: "checkmark")
            if let shownSongCount { Text(AlbumFormatting.songs(shownSongCount)) }
        }
    }

    @ViewBuilder
    private func choiceTitle(_ title: String, isShown: Bool) -> some View {
        if isShown { SwiftUI.Label(title, systemImage: "checkmark") } else { Text(verbatim: title) }
    }

    /// "Deezer · 2020 · 10 songs"
    private func details(of twin: AllstarrAlbumTwins.Twin) -> String {
        var parts: [String] = []
        if let name = twin.provider?.name { parts.append(name) }
        if let year = twin.year { parts.append(year.formatted(.number.grouping(.never))) }
        if let count = twin.songCount, count > 0 { parts.append(AlbumFormatting.songs(count)) }
        return parts.joined(separator: " · ")
    }
}

/// Which of the album's two lists the page shows on an allstarr server: allstarr's whole album, or only the
/// media server's songs.
struct AlbumLibraryChoice {
    var showsLibraryOnly: Bool
    /// The two lists' sizes, nil while the library's album hasn't loaded.
    var librarySongCount: Int?
    var wholeSongCount: Int?
    /// The service album this page shows, when it was picked from the library album's menu.
    var servicePageID: String? = nil
    var select: @MainActor (Bool) -> Void

    /// Only when the two lists differ: otherwise the second entry would show the same songs as the first.
    var offersLibraryOnly: Bool {
        guard let librarySongCount, let wholeSongCount else { return false }
        return wholeSongCount > librarySongCount
    }
}

/// One source's mark and name on the album's source line, as the services line draws each of its sources.
struct AlbumSourceLabel: View {
    let provider: AllstarrProvider
    var iconStyle: SongProviderIcon.Style = .neutral

    var body: some View {
        HStack(spacing: 5) {
            SongProviderIcon(provider: provider, size: 20, style: iconStyle)
            Text(provider.name).lineLimit(1)
        }
        .font(.caption)
        .padding(.top, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Source: \(provider.name)"))
    }
}
