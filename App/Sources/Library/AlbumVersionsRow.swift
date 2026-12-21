import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The album's sources, as the menu on the header's line of where the album is: the library's copy, shown now and
/// checked, and the same album on each of the listener's services it was recognized on. Picking one shows that
/// source's album in this page's place. Releases that may be other editions follow under their own heading.
struct AlbumVersionsMenu<Label: View>: View {
    let twins: AllstarrAlbumTwins
    /// How many songs the page shows now, for the checked library entry.
    var shownSongCount: Int? = nil
    /// On an allstarr server: allstarr's whole album, checked by default, and the media server's own songs.
    var libraryChoice: AlbumLibraryChoice? = nil
    let open: @MainActor (AllstarrAlbumTwins.Twin) -> Void
    @ViewBuilder let label: () -> Label
    @Environment(AccountManager.self) private var accounts: AccountManager?

    /// Only albums whose page can open are offered.
    private var others: [AllstarrAlbumTwins.Twin] { twins.couldBe.filter { $0.pageID != nil } }

    /// Whether there is any version to open.
    static func offersChoices(_ twins: AllstarrAlbumTwins) -> Bool {
        !twins.serviceSources.isEmpty || twins.couldBe.contains { $0.pageID != nil }
    }

    private var libraryName: String {
        accounts?.currentCapabilities?.library?.provider.name ?? String(localized: "Your Library")
    }

    var body: some View {
        Menu {
            Section {
                if let libraryChoice, accounts?.currentMusicConnection?.isAllstarr == true {
                    let librarySongs = libraryChoice.librarySongCount ?? shownSongCount ?? 0
                    Button {
                        libraryChoice.select(false)
                    } label: {
                        if libraryChoice.showsLibraryOnly || libraryChoice.servicePageID != nil {
                            Text(verbatim: "allstarr")
                        } else {
                            SwiftUI.Label {
                                Text(verbatim: "allstarr")
                            } icon: {
                                Image(systemName: "checkmark")
                            }
                        }
                        Text(songs(librarySongs + twins.missingSongs.count))
                    }
                    // The media server's own songs, when allstarr's album has more of them.
                    if !twins.missingSongs.isEmpty {
                        Button {
                            libraryChoice.select(true)
                        } label: {
                            if libraryChoice.showsLibraryOnly, libraryChoice.servicePageID == nil {
                                SwiftUI.Label(libraryName, systemImage: "checkmark")
                            } else {
                                Text(libraryName)
                            }
                            Text(songs(librarySongs))
                        }
                    }
                } else {
                    Button {
                    } label: {
                        SwiftUI.Label(libraryName, systemImage: "checkmark")
                        if let shownSongCount { Text(songs(shownSongCount)) }
                    }
                }
                // Every service the album is on, in the listener's search order.
                ForEach(twins.serviceSources) { twin in
                    let name = twin.provider?.name ?? String(localized: "Your Service")
                    let isShown = twin.pageID == libraryChoice?.servicePageID
                    Button {
                        if !isShown { open(twin) }
                    } label: {
                        if isShown { SwiftUI.Label(name, systemImage: "checkmark") } else { Text(name) }
                        if !twin.isAvailable {
                            Text("Not answering right now")
                        } else if let count = twin.songCount, count > 0 {
                            Text(songs(count))
                        }
                    }
                    .disabled(!twin.isAvailable && !isShown)
                }
            }
            if !others.isEmpty {
                Section("Other Versions") {
                    ForEach(others) { twin in
                        Button {
                            open(twin)
                        } label: {
                            Text(MediaTitleFormatting.album(twin.title))
                            Text(details(of: twin))
                        }
                        .accessibilityHint(twin.reason ?? "")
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

    private func songs(_ count: Int) -> String {
        String(AttributedString(localized: "^[\(count) song](inflect: true)").characters)
    }

    /// "Deezer · 2020 · 10 songs"
    private func details(of twin: AllstarrAlbumTwins.Twin) -> String {
        var parts: [String] = []
        if let name = twin.provider?.name { parts.append(name) }
        if let year = twin.year { parts.append(year.formatted(.number.grouping(.never))) }
        if let count = twin.songCount, count > 0 {
            parts.append(String(AttributedString(localized: "^[\(count) song](inflect: true)").characters))
        }
        return parts.joined(separator: " · ")
    }
}

/// Which of the album's two lists the page shows on an allstarr server: allstarr's whole album, or only the
/// media server's songs.
struct AlbumLibraryChoice {
    var showsLibraryOnly: Bool
    var librarySongCount: Int?
    /// The service album this page shows, when it was picked from the library album's menu.
    var servicePageID: String? = nil
    var select: @MainActor (Bool) -> Void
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
