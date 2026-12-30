import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// A playlist's server mosaic, four distinct album covers, or the shared artwork placeholder.
struct PlaylistMosaic: View {
    let urls: [URL]

    private var covers: [URL] { MixPresentation.mosaicCovers(urls) }

    var body: some View {
        GeometryReader { geometry in
            if covers.count == 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        cover(0)
                        cover(1)
                    }
                    HStack(spacing: 0) {
                        cover(2)
                        cover(3)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            } else {
                ArtworkImage(url: covers.first, cornerRadius: 0)
            }
        }
        .accessibilityHidden(true)
    }

    /// The colors of the picture as it is drawn: of the first cover, with how light or dark all of its covers are.
    static func palette(for urls: [URL]) async -> ArtworkPalette? {
        let covers = MixPresentation.mosaicCovers(urls)
        guard covers.count == 4 else { return await ArtworkPalette.load(from: covers.first) }
        async let first = ArtworkPalette.load(from: covers[0])
        async let second = ArtworkPalette.load(from: covers[1])
        async let third = ArtworkPalette.load(from: covers[2])
        async let fourth = ArtworkPalette.load(from: covers[3])
        return await .mosaic([first, second, third, fourth])
    }

    private func cover(_ index: Int) -> some View {
        ArtworkImage(url: covers[index], cornerRadius: 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum PlaylistFormatting {
    static func songs(_ count: Int) -> String {
        CachedFormatting.count(count, noun: "song") {
            String(AttributedString(localized: "^[\($0) song](inflect: true)").characters)
        }
    }
    static func playlists(_ count: Int) -> String {
        CachedFormatting.count(count, noun: "playlist") {
            String(AttributedString(localized: "^[\($0) playlist](inflect: true)").characters)
        }
    }

    static func metadata(_ playlist: PlaylistSummary) -> String {
        let minutes = Int(max(0, playlist.duration.isFinite ? playlist.duration : 0)) / 60
        // Some servers report 0 for a playlist's length, others one for songs that are gone; show the song count alone.
        guard minutes > 0, playlist.songCount > 0 else { return songs(playlist.songCount) }
        let duration =
            minutes >= 60
            ? String(
                localized:
                    "\((minutes / 60).formatted(.number.grouping(.never))) hr \((minutes % 60).formatted(.number.grouping(.never))) min",
                comment: "Playlist duration in hours and minutes.")
            : String(
                localized: "\(minutes.formatted(.number.grouping(.never))) min",
                comment: "Playlist duration in minutes.")
        return "\(songs(playlist.songCount)) · \(duration)"
    }

    static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "" }
        let total = Int(seconds)
        return Duration.seconds(total).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
    }
}

struct PlaylistSummaryRow: View {
    let summary: PlaylistSummary
    var subtitle: String? = nil
    var showsChevron = true
    var isAdded = false
    /// Where the playlist lives, on a page that offers playlists of more than one place.
    var home: AllstarrProvider? = nil
    /// Library lists draw a divider from the name, never under the picture.
    var showsDivider = false

    var body: some View {
        OpeningRowLabel(
            title: summary.name, subtitle: subtitle ?? PlaylistFormatting.metadata(summary), showsDivider: showsDivider,
            picture: { PlaylistMosaic(urls: [summary.artworkURL].compactMap { $0 }) },
            trailing: {
                if isAdded {
                    Image(systemName: "checkmark")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(SongbirdColor.accent)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                } else if showsChevron {
                    RowChevron()
                }
                if let home {
                    SongProviderIcon(provider: home, size: 26)
                        .accessibilityHidden(true)
                }
            }
        )
        .accessibilityElement(children: .combine)
    }
}

struct NewPlaylistRow: View {
    var size: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "plus")
                .font(.system(size: size == 56 ? 24 : 22, weight: .semibold))
                .frame(width: size, height: size)
                .background(
                    Color(.secondarySystemBackground),
                    in: .rect(cornerRadius: size == 56 ? SongbirdRadius.cover : SongbirdRadius.coverRow)
                )
                .accessibilityHidden(true)
            Text("New Playlist…")
                .font(.system(size: titleSize, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(SongbirdColor.accent)
        .padding(.vertical, size == 56 ? 7 : 8)
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}

extension View {
    func playlistContextMenu(_ playlist: PlaylistSummary) -> some View {
        modifier(PlaylistContextMenu(playlist: playlist))
    }
}

private struct PlaylistContextMenu: ViewModifier {
    let playlist: PlaylistSummary
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(PinnedPlaylists.self) private var pins
    @State private var isLoading = false
    @State private var showsError = false
    @State private var showsNotOnPhone = false
    @State private var showsEmpty = false

    func body(content: Content) -> some View {
        content
            .contextMenu { menu }
            .accessibilityActions { accessibilityButtons }
            .rarely(showsError || showsEmpty || showsNotOnPhone) {
                $0
                    .alert("Couldn't load playlist", isPresented: $showsError) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Try again.")
                    }
                    .alert("No songs yet", isPresented: $showsEmpty) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Add songs to this playlist to play it.")
                    }
                    .alert("Playlist isn't downloaded", isPresented: $showsNotOnPhone) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Connect to your server to play this playlist, or download it before going offline.")
                    }
            }
    }

    /// In the order of an album's menu.
    @ViewBuilder
    private var menu: some View {
        ControlGroup { queueButtons }
        Section { playButtons }
        Section {
            pinButtons
            PlaylistHideMenuItem(playlist: playlist)
            PlaylistDownloadMenuItems(playlist: playlist, detail: nil)
        }
    }

    /// What the menu does, one action each.
    @ViewBuilder
    private var accessibilityButtons: some View {
        playButtons
        queueButtons
        pinButtons
        PlaylistHideMenuItem(playlist: playlist)
        PlaylistDownloadMenuItems(playlist: playlist, detail: nil, accessibilityOnly: true)
    }

    @ViewBuilder
    private var playButtons: some View {
        Button("Play", systemImage: "play.fill") { perform(.play) }
            .disabled(isLoading)
        Button("Shuffle", systemImage: "shuffle") { perform(.shuffle) }
            .disabled(isLoading)
    }

    @ViewBuilder
    private var queueButtons: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { perform(.next) }
            .disabled(isLoading)
        Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") { perform(.queue) }
            .disabled(isLoading)
    }

    @ViewBuilder
    private var pinButtons: some View {
        if accounts.musicFeatures.showsPlaylistPins {
            Button(
                pins.isPinned(playlist.id) ? String(localized: "Unpin") : String(localized: "Pin to Top"),
                systemImage: pins.isPinned(playlist.id) ? "pin.slash" : "pin"
            ) {
                if pins.isPinned(playlist.id) { pins.unpin(playlist.id) } else { pins.pin(playlist) }
            }
            if pins.isPinned(playlist.id) {
                Button("Edit Pins", systemImage: "arrow.up.arrow.down") { pins.showsEditor = true }
            }
        }
    }

    private func perform(_ action: PlaylistPlaybackAction) {
        guard !isLoading else { return }
        // Offline the server can't be asked for the playlist: its songs on this iPhone play, as on its page.
        if OfflinePages.isOffline(accounts: accounts) {
            let accountID = accounts.currentAccountId
            let saved = OnPhoneLibrary.shared.playlist(id: playlist.id, summary: playlist, accountID: accountID)
            guard
                let here = OfflinePages.onPhone(
                    saved?.entries.map(\.song.track) ?? [], startingAt: nil, accountID: accountID)
            else {
                showsNotOnPhone = true
                return
            }
            switch action {
            case .play, .shuffle:
                player.play(
                    here.tracks, context: QueueContext(kind: .playlist, id: playlist.id, title: playlist.name),
                    shuffle: action == .shuffle)
            case .queue:
                player.playLast(here.tracks)
                QueueConfirmation.show(next: false)
            case .next:
                player.playNext(here.tracks)
                QueueConfirmation.show(next: true)
            }
            return
        }
        guard let connection = accounts.currentMusicConnection else { return }
        let accountID = accounts.currentAccountId
        isLoading = true
        // Taken before the songs load, so something else started meanwhile stays: a slow playlist replaced it.
        let startsPlaying = [.play, .shuffle].contains(action)
        let requestToken = startsPlaying ? player.beginPlaybackRequest() : nil
        Task { @MainActor in
            defer { isLoading = false }
            do {
                let detail = try await connection.musicLibrary.playlist(id: playlist.id)
                guard accountID == accounts.currentAccountId,
                    requestToken == nil || player.playbackRequestToken == requestToken
                else { return }
                let tracks = detail.entries.map(\.song.track)
                guard !tracks.isEmpty else {
                    showsEmpty = true
                    return
                }
                switch action {
                case .play, .shuffle:
                    player.play(
                        tracks, context: QueueContext(kind: .playlist, id: playlist.id, title: playlist.name),
                        shuffle: action == .shuffle, requestToken: requestToken)
                case .queue:
                    player.playLast(tracks)
                    QueueConfirmation.show(next: false)
                case .next:
                    player.playNext(tracks)
                    QueueConfirmation.show(next: true)
                }
            } catch {
                guard accountID == accounts.currentAccountId,
                    requestToken == nil || player.playbackRequestToken == requestToken
                else { return }
                showsError = true
            }
        }
    }
}

private enum PlaylistPlaybackAction { case play, shuffle, queue, next }

/// Hides a playlist from every playlist list on this iPhone, or brings it back. Search still finds it.
struct PlaylistHideMenuItem: View {
    let playlist: PlaylistSummary
    @Environment(AccountManager.self) private var accounts
    @Environment(PinnedPlaylists.self) private var pins
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isHidden = accounts.hiddenPlaylists.isHidden(playlist.id, for: accounts.currentAccountId)
        Button(
            isHidden ? String(localized: "Show in Library") : String(localized: "Hide from Library"),
            systemImage: isHidden ? "eye" : "eye.slash"
        ) {
            guard let accountID = accounts.currentAccountId else { return }
            if isHidden {
                accounts.hiddenPlaylists.unhide(playlist.id, for: accountID)
            } else {
                withAnimation(reduceMotion ? nil : SongbirdMotion.large) {
                    PlaylistHiding.hide(playlist, accountID: accountID, accounts: accounts, pins: pins)
                }
            }
        }
        .disabled(accounts.currentAccountId == nil)
    }
}

@MainActor
enum PlaylistHiding {
    /// Hides the playlist, unpins it, and takes it out of the saved list the other playlist lists start from.
    static func hide(_ playlist: PlaylistSummary, accountID: UUID, accounts: AccountManager, pins: PinnedPlaylists) {
        if pins.isPinned(playlist.id) { pins.unpin(playlist.id) }
        accounts.hiddenPlaylists.hide(playlist, for: accountID)
        Task {
            guard
                var saved = await ScreenResponseCache.load(
                    [PlaylistSummary].self, accountID: accountID, key: "playlists"),
                saved.contains(where: { $0.id == playlist.id })
            else { return }
            saved.removeAll { $0.id == playlist.id }
            await ScreenResponseCache.save(saved, accountID: accountID, key: "playlists")
        }
    }
}

@MainActor
enum PlaylistConfirmation {
    static func show(_ message: String) {
        guard
            let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
            let window = scene.windows.first(where: \.isKeyWindow)
        else { return }
        let toast = UIView()
        toast.backgroundColor = .secondarySystemBackground
        toast.layer.cornerRadius = SongbirdRadius.control
        toast.isUserInteractionEnabled = false
        toast.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = message
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false
        toast.addSubview(label)
        window.addSubview(toast)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: toast.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: toast.bottomAnchor, constant: -12),
            label.leadingAnchor.constraint(equalTo: toast.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: toast.trailingAnchor, constant: -16),
            toast.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor, constant: 12),
            toast.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            toast.leadingAnchor.constraint(
                greaterThanOrEqualTo: window.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            toast.trailingAnchor.constraint(
                lessThanOrEqualTo: window.safeAreaLayoutGuide.trailingAnchor, constant: -20),
        ])
        UIAccessibility.post(notification: .announcement, argument: message)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            toast.removeFromSuperview()
        }
    }
}

/// What Apple Music shows after Play Next or Play Last: a small card low in the middle of the screen with the
/// action's glyph and a few words, fading in and out by itself.
@MainActor
enum QueueConfirmation {
    static func show(next: Bool) {
        show(
            next ? String(localized: "Playing Next") : String(localized: "Added to Queue"),
            systemImage: next ? "text.line.first.and.arrowtriangle.forward" : "text.line.last.and.arrowtriangle.forward"
        )
    }

    private static weak var shown: UIView?

    /// `seconds` is how long it stays; a sentence takes longer to read than the name of an action.
    static func show(_ message: String, systemImage: String, seconds: Double = 1.4) {
        guard
            let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
            let window = scene.windows.first(where: \.isKeyWindow)
        else { return }
        shown?.removeFromSuperview()
        let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        card.layer.cornerRadius = 18
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        card.isUserInteractionEnabled = false
        card.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: systemImage))
        icon.tintColor = .label
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title3, scale: .medium)
        let label = UILabel()
        label.text = message
        label.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 0
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.axis = .horizontal
        row.spacing = 10
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(row)
        window.addSubview(card)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -14),
            row.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -18),
            card.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: window.centerYAnchor, constant: window.bounds.height * 0.28),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: window.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(lessThanOrEqualTo: window.safeAreaLayoutGuide.trailingAnchor, constant: -20),
        ])
        shown = card
        card.alpha = 0
        card.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        UIView.animate(withDuration: 0.2) {
            card.alpha = 1
            if !reduceMotion { card.transform = .identity }
        }
        UIAccessibility.post(notification: .announcement, argument: message)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            UIView.animate(withDuration: 0.3, animations: { card.alpha = 0 }) { _ in card.removeFromSuperview() }
        }
    }
}

#Preview("Playlist rows") {
    VStack(spacing: 0) {
        NewPlaylistRow()
        PlaylistSummaryRow(
            summary: PlaylistSummary(id: "night-drives", name: "Night Drives", songCount: 32, duration: 7_440))
    }
    .padding(.horizontal, SongbirdSpacing.page)
}
