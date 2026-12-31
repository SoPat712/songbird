import DesignSystem
import LyricsKit
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Picks a few lines of a song and shares them as a picture with its cover.
struct LyricsPictureSheet: View {
    let song: LibraryTrack
    /// The line held in the player, by its place in the lyrics.
    var line: Int?
    /// For fixtures, which have no server to load them from.
    var lyrics: Lyrics?

    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(LyricsPrefetcher.self) private var prefetcher: LyricsPrefetcher?
    @Environment(\.dismiss) private var dismiss
    @State private var downloads = DownloadManager.shared
    @State private var loader = NowPlayingLyricsLoader()
    @State private var subsonicLoader = SubsonicLyricsLoader()
    /// Stays as it is once it is here: other lyrics from the server would take the picked lines away.
    @State private var opened: Opened?

    private struct Opened {
        let lyrics: Lyrics
        let lines: [LyricsPictureLine]
        let startLine: Int
    }

    private var isPlayingSong: Bool { player?.currentTrack?.id == song.id }

    private var state: NowPlayingLyricsLoader.State {
        if let lyrics { return .showing(lyrics, refreshing: false) }
        if isPlayingSong, let playing = PlayingLyrics.current?.state, case .showing = playing { return playing }
        return accounts?.currentServerKind == .subsonic ? subsonicLoader.state : loader.state
    }

    var body: some View {
        VStack(spacing: 0) {
            if let opened {
                LyricsPicturePicker(
                    song: song.track, lyrics: opened.lyrics, lines: opened.lines, startLine: opened.startLine
                ) { dismiss() }
            } else {
                LyricsPictureHeader(note: nil) { dismiss() }
                missingLyrics.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheetShape(phone: [.large], cornerRadius: 36, pad: .wide, padCornerRadius: 36)
        .modifier(SongTintedTheme(artworkURL: song.track.artworkURL, isPlaying: player?.isPlaying == true))
        .onChange(of: state, initial: true) { _, state in
            if opened == nil, case .showing(let lyrics, _) = state { open(lyrics) }
        }
        .task(id: request) { await load() }
    }

    @ViewBuilder
    private var missingLyrics: some View {
        switch state {
        case .waiting: message(String(localized: "Lyrics will load when you're back online"))
        case .failed: message(String(localized: "Couldn't load lyrics"))
        // Lyrics that are nothing but notes for an instrumental have no line to pick.
        case .none, .showing: message(String(localized: "No lyrics for this song"))
        case .idle, .loading: LoadingDots(color: .white).accessibilityLabel("Loading lyrics")
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.body.weight(.semibold))
            .foregroundStyle(.secondaryText)
            .multilineTextAlignment(.center)
            .padding(24)
    }

    /// Starts with the held line, or with the one being sung when the sheet is opened from the menu.
    private func open(_ lyrics: Lyrics) {
        let lines = LyricsPictureLine.lines(of: lyrics)
        guard !lines.isEmpty else { return }
        var startLine: Int?
        if let line {
            startLine = LyricsPictureLine.position(of: line, in: lines)
        } else if isPlayingSong, let player {
            startLine = LyricsPictureLine.position(
                at: player.lyricsClock.position(at: PlaybackTimingAnchor.currentHostTime), of: lyrics, in: lines)
        }
        opened = Opened(lyrics: lyrics, lines: lines, startLine: startLine ?? 0)
    }

    // MARK: Loading, for a song that isn't playing

    private struct Request: Equatable {
        let jellyfin: NowPlayingLyricsRequest
        let subsonic: SubsonicLyricsRequest
    }

    private var request: Request? {
        guard opened == nil, lyrics == nil, let accounts else { return nil }
        let isSubsonic = accounts.currentServerKind == .subsonic
        let usesDownloads = downloads.accountId == accounts.currentAccountId
        let isOffline = usesDownloads && downloads.isOffline
        let isDownloaded = usesDownloads && downloads.isDownloaded(song.id)
        // Without it a download's lyrics from LRCLIB would give way to the server's plain ones.
        let lrclib = accounts.lrclibSong(for: song.track)
        return Request(
            jellyfin: NowPlayingLyricsRequest(
                itemId: isSubsonic ? nil : song.id,
                source: ItemFactsConnectionID(
                    accountId: accounts.currentAccountId, connection: accounts.currentConnection,
                    capabilities: accounts.currentCapabilities
                ),
                allstarrRich: accounts.currentCapabilities?.supports(.lyricsRich) == true,
                selection: factsStore?.lyricsSources(for: song.id)?.chosen,
                generation: factsStore?.generation, revision: prefetcher?.revision, isOffline: isOffline,
                isDownloaded: isDownloaded, lrclib: lrclib
            ),
            subsonic: SubsonicLyricsRequest(
                itemID: song.id, source: accounts.currentLibrarySource,
                isEnabled: isSubsonic && accounts.musicFeatures.showsLyrics, isOffline: isOffline,
                networkRevision: downloads.networkChanges, isDownloaded: isDownloaded, lrclib: lrclib
            )
        )
    }

    private func load() async {
        guard let request, let accounts else { return }
        loader.update(request.jellyfin, connection: accounts.currentConnection, prefetcher: prefetcher)
        await subsonicLoader.load(request.subsonic, connection: accounts.currentMusicConnection)
    }
}

struct LyricsPictureHeader: View {
    let note: String?
    let close: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Share lyrics")
                    .font(.title2.weight(.heavy))
                    .accessibilityAddTraits(.isHeader)
                if let note {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                        .contentTransition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SheetCloseButton(close: close)
                // The 44-point button doesn't make the title's row taller than its words.
                .padding(.vertical, -8)
        }
        .padding(.horizontal, 18)
        .padding(.top, 28)
        .padding(.bottom, 14)
    }
}
