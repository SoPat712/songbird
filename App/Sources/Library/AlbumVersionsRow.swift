import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The other versions of a library album, as a menu on the header's line of where the album is: the album on the
/// listener's service when it's proven to be this one (its missing songs are already in the list), and the albums
/// it could be otherwise. Picking one swaps the page to it.
struct AlbumVersionsMenu<Label: View>: View {
    let twins: AllstarrAlbumTwins
    let open: @MainActor (AllstarrAlbumTwins.Twin) -> Void
    @ViewBuilder let label: () -> Label

    private var proven: AllstarrAlbumTwins.Twin? { twins.serviceAlbum }
    /// Only albums whose page can open are offered.
    private var others: [AllstarrAlbumTwins.Twin] { twins.couldBe.filter { $0.pageID != nil } }

    /// Whether there is any version to open.
    static func offersChoices(_ twins: AllstarrAlbumTwins) -> Bool {
        twins.serviceAlbum?.pageID != nil || twins.couldBe.contains { $0.pageID != nil }
    }

    var body: some View {
        Menu {
            Section(line) {
                if let proven, proven.pageID != nil {
                    Button {
                        open(proven)
                    } label: {
                        Text("Open Full Album on \(proven.provider?.name ?? String(localized: "Your Service"))")
                        Text(details(of: proven))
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
        .accessibilityHint(String(localized: "Shows other versions of this album"))
    }

    /// "With 4 songs from Deezer", "Also on Deezer" when the library has every song, or "2 other versions".
    private var line: String {
        if let proven {
            let service = proven.provider?.name ?? String(localized: "your service")
            let missing = twins.missingSongs.count
            guard missing > 0 else { return String(localized: "Also on \(service)") }
            let songs = String(AttributedString(localized: "^[\(missing) song](inflect: true)").characters)
            return String(localized: "With \(songs) from \(service)")
        }
        let count = others.count
        return String(AttributedString(localized: "^[\(count) other version](inflect: true)").characters)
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
