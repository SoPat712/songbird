import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

// The parts every song row shares: star gutter · cover with its download badge · title with E /
// subtitle with the duration · source icon · •••.

/// The "…" a song row opens its actions from.
struct SongRowMoreLabel: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.body.weight(.semibold))
            // Its 44-point frame stays put, so past the largest standard size the glyph stops growing: at accessibility
            // sizes it filled the frame and ran into the source mark beside it.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.secondaryText)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }
}

extension EnvironmentValues {
    /// A list whose songs are being moved and removed. Their "…" makes way for the list's own handles. Not read from
    /// the list's `editMode`: that is a binding, new with every update of the page, and each would redraw every row.
    @Entry var songListIsEdited = false

    /// A list with the A–Z letters at its side. On a phone their touch area lies right beside the rows, so the rows' own
    /// buttons stay out of it (`reachesIntoMargin`).
    @Entry var songRowsAreBesideLetters = false

    /// What a row takes back of the space beside the symbol of its last button.
    fileprivate var songRowOverhang: CGFloat { songRowsAreBesideLetters && widePage == nil ? 0 : 13 }
}

private struct ReachesIntoMargin: ViewModifier {
    @Environment(\.songRowOverhang) private var overhang

    func body(content: Content) -> some View { content.padding(.trailing, -overhang) }
}

/// The room a row keeps for the "…" its `songContextMenu(moreInset:)` puts there.
struct SongRowMoreSpace: View {
    @Environment(\.songRowOverhang) private var overhang
    @Environment(\.songListIsEdited) private var songListIsEdited

    var body: some View {
        Color.clear
            .frame(width: songListIsEdited ? 0 : 44 - overhang, height: 44)
            .accessibilityHidden(true)
    }
}

/// The ••• that ends every song row: the song's menu, the same one a long press opens.
struct SongRowMoreButton: View {
    let song: LibraryTrack
    /// For rows whose song doesn't know whether it's a favorite (On this iPhone), the menu asks the server.
    var loadsFavorite = false

    var body: some View {
        SongRowMoreLabel()
            .songMenu(song, loadsFavorite: loadsFavorite)
            .reachesIntoMargin()
            .accessibilityLabel(Self.name(of: song))
    }

    /// Names the song: with VoiceOver a list was "More" after "More".
    static func name(of song: LibraryTrack) -> String {
        String(localized: "More actions for \(MediaTitleFormatting.song(song.track.title))")
    }
}

extension View {
    /// For the 44-point button a song row ends with: its symbol ends on the line the headings, dividers and buttons of
    /// the page end on, and the rest of its touch area reaches into the page's margin. It goes around the button: a
    /// menu takes touches only within its own frame, so moving its label out of that frame made the area smaller.
    func reachesIntoMargin() -> some View {
        modifier(ReachesIntoMargin())
    }

    /// A downloaded song's mark, on the corner of its cover instead of among the row's icons.
    func songCoverDownloadBadge(itemId: String) -> some View {
        modifier(SongCoverDownloadBadge(itemId: itemId))
    }
}

private struct SongCoverDownloadBadge: ViewModifier {
    let itemId: String
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var downloads = DownloadManager.shared

    private var isDownloaded: Bool {
        guard let accountId = accounts?.currentAccountId else { return false }
        return downloads.accountId == accountId && downloads.isDownloaded(itemId)
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomTrailing) {
            if isDownloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.55))
                    .padding(2)
                    .accessibilityLabel("Downloaded")
            }
        }
    }
}
