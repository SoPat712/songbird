import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// What Home and the Library pages share to stay the same pages offline: they are drawn from
/// what they last saved, what is on the phone is in full color and plays, the rest keeps its cover, greyed.
@MainActor
enum OfflinePages {
    /// Whether the current account's pages are drawn from what they saved and ask the server nothing: Offline mode
    /// is on, or the server doesn't answer.
    static func isOffline(accounts: AccountManager, downloads: DownloadManager = .shared) -> Bool {
        isOffline(accountID: accounts.currentAccountId, downloads: downloads)
    }

    /// The same by the account alone, for a page's model, which is handed the account it loads for.
    static func isOffline(accountID: UUID?, downloads: DownloadManager = .shared) -> Bool {
        guard let accountID else { return false }
        let memory = OfflineModeMemory.shared
        let knowsAccount = downloads.accountId == accountID
        // Until this account's download settings have been read, its switch is whatever it last was.
        if memory.isOn(for: accountID), !(knowsAccount && memory.isConfirmed(for: accountID)) { return true }
        return knowsAccount && downloads.isOffline
    }

    /// What a pull to refresh does on a page drawn from saved data: the server is looked for again, and the page
    /// loads by itself once it answers. In Offline mode nothing is asked.
    static func lookForServer(accounts: AccountManager, downloads: DownloadManager = .shared) async {
        guard let accountID = accounts.currentAccountId, downloads.accountId == accountID,
            !downloads.settings.offlineMode, !OfflineModeMemory.shared.isOn(for: accountID)
        else { return }
        await downloads.refresh()
    }

    /// What a page plays offline: only its songs that are on this iPhone, the tapped one keeping its place among
    /// them. Nil when none of them is here, or when the tapped one isn't: another song doesn't start in its place.
    static func onPhone(
        _ tracks: [PlayableTrack], startingAt index: Int?, accountID: UUID?
    ) -> (tracks: [PlayableTrack], start: Int?)? {
        OnPhoneLibrary.shared.index(accountID: accountID).playable(tracks, startingAt: index)
    }

    /// Whether Play has anything to start: always with the server in reach, else only when one of the songs is on
    /// the phone.
    static func canPlay(_ tracks: @autoclosure () -> [PlayableTrack], accounts: AccountManager) -> Bool {
        guard isOffline(accounts: accounts) else { return true }
        return OnPhoneLibrary.shared.index(accountID: accounts.currentAccountId).holds(anyOf: tracks().map(\.id))
    }
}

private struct OnPhoneIndexKey: EnvironmentKey {
    static let defaultValue: OnPhoneIndex? = nil
}

extension EnvironmentValues {
    /// What is on the phone, while the page is drawn from saved data. Nil while the server answers, when everything
    /// is in full color.
    var onPhoneIndex: OnPhoneIndex? {
        get { self[OnPhoneIndexKey.self] }
        set { self[OnPhoneIndexKey.self] = newValue }
    }
}

extension View {
    /// Offline, a tile for something that isn't on the phone keeps its place and its cover, greyed. Its menu and
    /// its own tap are off; given `opening`, an album or a playlist, a tap still opens that page, which shows what
    /// the phone kept of it, greyed, or its shape with empty rows.
    /// Without it the tile doesn't open, as a release that isn't in the library.
    func offlineDimmed(_ isUnavailable: Bool, opening value: AnyHashable? = nil) -> some View {
        modifier(OfflineDimming(isUnavailable: isUnavailable, opening: value))
    }

    /// The same for a tile whose page is opened by an action of the page's own, as a mix's is: greyed, a tap
    /// anywhere on it runs `open`.
    func offlineDimmed(_ isUnavailable: Bool, open: @escaping @MainActor () -> Void) -> some View {
        modifier(OfflineDimming(isUnavailable: isUnavailable, open: open))
    }

    /// Greys a song row's cover while its page is drawn from saved data and the song isn't on the phone. The row's
    /// own dimming and its "isn't downloaded" note come with its song menu (`SongDownloadStatus`).
    func offlineSongCover(_ songID: String) -> some View {
        modifier(OfflineSongCover(songID: songID))
    }
}

/// How far what isn't on the phone is greyed while offline. A little colour stays
/// (it was no colour at 0.45, which greyed out too much).
enum OfflineDim {
    static let saturation = 0.35
    static let opacity = 0.7
    /// A song row keeps its words readable; its cover is greyed like a tile's.
    static let rowOpacity = 0.6
}

private struct OfflineDimming: ViewModifier {
    let isUnavailable: Bool
    var opening: AnyHashable?
    var open: (@MainActor () -> Void)?
    @Environment(BrowseRouter.self) private var router: BrowseRouter?

    /// What a tap on the greyed tile does, when it opens anything.
    private var opens: (@MainActor () -> Void)? {
        if let open { return open }
        guard let opening, let router else { return nil }
        return { router.show(opening) }
    }

    func body(content: Content) -> some View {
        content
            .saturation(isUnavailable ? OfflineDim.saturation : 1)
            .opacity(isUnavailable ? OfflineDim.opacity : 1)
            .disabled(isUnavailable)
            .overlay {
                // Over the tile, which is off: the tap opens the page and nothing else of the tile answers.
                if isUnavailable, let opens {
                    Button {
                        opens()
                    } label: {
                        Color.clear.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open")
                    .accessibilityHint("Not downloaded. Shows what this \(ThisDevice.name) kept of it.")
                }
            }
            // Beside the tile's own label and value, as a song row says how its download stands.
            .accessibilityCustomContent(
                AccessibilityCustomContentKey("Download status"), isUnavailable ? Text("Not downloaded") : nil,
                importance: .high
            )
    }
}

private struct OfflineSongCover: ViewModifier {
    let songID: String
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var cachedSongs = CachedSongsIndex.shared

    func body(content: Content) -> some View {
        content.saturation(isUnavailable ? OfflineDim.saturation : 1)
    }

    private var isUnavailable: Bool {
        guard let onPhone, !onPhone.holds(song: songID) else { return false }
        // A song kept from listening before its details were stored is known to the cache by id alone.
        return !(cachedSongs.accountId == accounts?.currentAccountId && cachedSongs.contains(songID))
    }
}

/// A list's or a grid's own shape, drawn empty and still: what a page shows offline where nothing was ever saved
/// for it. It doesn't shimmer, as nothing is on its way.
struct SavedPagePlaceholder: View {
    var layout: ShimmerSkeleton.Layout = .rows
    var count = 6
    var artworkSize: CGFloat = 44
    var artworkCornerRadius: CGFloat = SongbirdRadius.coverRow
    /// How a grid's covers are laid out, and the width they share; without one it has the fewest columns.
    var covers = CoverLayout.large
    var width: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if layout == .grid {
                LazyVGrid(
                    columns: covers.columns(
                        width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize),
                    alignment: .leading, spacing: covers.rowSpacing
                ) {
                    ForEach(0..<count, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 6) {
                            RoundedRectangle(cornerRadius: SongbirdRadius.cover)
                                .fill(Color(.systemGray5))
                                .aspectRatio(1, contentMode: .fit)
                            ShimmerSkeletonBar(width: 110, height: 15)
                            ShimmerSkeletonBar(width: 80, height: 12)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in
                        ShimmerSkeletonRow(
                            layout: layout, index: index, artworkSize: artworkSize,
                            artworkCornerRadius: artworkCornerRadius
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Nothing saved to show offline")
    }
}

extension SavedPagePlaceholder {
    /// A page of covers in the listener's own layout, rows included.
    init(covers: CoverLayout, width: CGFloat, isAccessibilitySize: Bool) {
        self.init(
            layout: covers == .list ? .rows : .grid,
            count: covers.placeholderCount(width: width, isAccessibilitySize: isAccessibilitySize), artworkSize: 48,
            covers: covers, width: width)
    }
}
