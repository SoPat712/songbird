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
    let open: @MainActor (AllstarrAlbumTwins.Twin) -> Void
    @ViewBuilder let label: () -> Label
    @Environment(AccountManager.self) private var accounts: AccountManager?

    private var proven: AllstarrAlbumTwins.Twin? { twins.serviceAlbum }
    /// Only albums whose page can open are offered.
    private var others: [AllstarrAlbumTwins.Twin] { twins.couldBe.filter { $0.pageID != nil } }

    /// Whether there is any version to open.
    static func offersChoices(_ twins: AllstarrAlbumTwins) -> Bool {
        twins.serviceAlbum?.pageID != nil || twins.couldBe.contains { $0.pageID != nil }
    }

    private var libraryName: String {
        accounts?.currentCapabilities?.library?.provider.name ?? String(localized: "Your Library")
    }

    var body: some View {
        Menu {
            Section {
                Button {
                } label: {
                    SwiftUI.Label(libraryName, systemImage: "checkmark")
                    if let shownSongCount { Text(songs(shownSongCount)) }
                }
                if let proven, proven.pageID != nil {
                    Button {
                        open(proven)
                    } label: {
                        Text(proven.provider?.name ?? String(localized: "Your Service"))
                        if let count = proven.songCount, count > 0 { Text(songs(count)) }
                    }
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
