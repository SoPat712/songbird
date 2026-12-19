import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// A line under a library album's header saying what the listener's services add to it, with a menu of its other
/// versions. With a proven service album the page already lists its missing songs, and the line says so; without
/// one, the menu offers the albums it could be, and picking one swaps the page to it.
struct AlbumVersionsRow: View {
    let twins: AllstarrAlbumTwins
    let open: @MainActor (AllstarrAlbumTwins.Twin) -> Void

    private var proven: AllstarrAlbumTwins.Twin? { twins.serviceAlbum }
    /// Only albums whose page can open are offered.
    private var others: [AllstarrAlbumTwins.Twin] { twins.couldBe.filter { $0.pageID != nil } }
    private var choices: [AllstarrAlbumTwins.Twin] {
        ([proven].compactMap { $0 }.filter { $0.pageID != nil }) + others
    }

    var body: some View {
        if !choices.isEmpty || !twins.missingSongs.isEmpty {
            Menu {
                if let proven, proven.pageID != nil {
                    Button {
                        open(proven)
                    } label: {
                        Text("Open Full Album on \(proven.provider?.name ?? String(localized: "Your Service"))")
                        Text(details(of: proven))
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
                HStack(spacing: 6) {
                    SongProviderIcon(provider: proven?.provider ?? others.first?.provider, size: 16)
                    Text(line)
                        .lineLimit(1)
                    if !choices.isEmpty {
                        Image(systemName: "chevron.up.chevron.down")
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, SongbirdSpacing.page)
                .padding(.top, 12)
                .padding(.bottom, 2)
                .contentShape(.rect)
            }
            .disabled(choices.isEmpty)
            .tint(nil)
            .accessibilityLabel(line)
            .accessibilityHint(choices.isEmpty ? "" : String(localized: "Shows other versions of this album"))
        }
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
