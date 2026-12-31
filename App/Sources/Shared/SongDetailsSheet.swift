import DesignSystem
import LyricsKit
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// How the details sheet looks: Now Playing's dark glass over its own stage, or the app's own look anywhere else,
/// following light and dark mode with no artwork tint.
enum SongDetailsStyle {
    case app
    case nowPlaying
}

struct SongDetailsSheet: View {
    let song: LibraryTrack
    var style: SongDetailsStyle = .app
    @Environment(AccountManager.self) private var accounts
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    // Optional: previews show the sheet with no player.
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.dismiss) private var dismiss
    @State private var detail: SongDetail?
    @State private var isOfflineDetail = false
    @State private var phoneCopy: PhoneCopy?
    @State private var isLoading = true
    @State private var hasError = false
    @State private var requestID = UUID()
    @State private var keptLrclibLyrics: Lyrics?

    /// The song's lyrics if they come from LRCLIB: those on screen for the playing song, or the ones kept for another.
    private var lrclibLyrics: Lyrics? {
        guard accounts.canUseLrclib else { return nil }
        guard player?.currentTrack?.id == song.id, let playing = PlayingLyrics.current?.lyrics else {
            return keptLrclibLyrics
        }
        return playing.isFromLrclib ? playing : nil
    }

    private var currentSong: LibraryTrack { detail?.song ?? song }

    private var file: SongDetailsFile {
        let downloads = DownloadManager.shared
        return SongDetailsFile(
            copy: phoneCopy,
            isDownload: downloads.accountId == accounts.currentAccountId && downloads.isDownloaded(song.id),
            isOffline: isOfflineDetail,
            playing: player?.currentTrack?.id == song.id ? player?.streamFormat : nil,
            isStreamed: factsStore?.facts(for: song.id)?.isExternal ?? song.id.hasPrefix("ext-"))
    }

    // Explicitly typed so the body stays cheap to type-check.
    private var showArtistAction: (@MainActor () -> Void)? {
        guard let router, let artistID = currentSong.track.artistId else { return nil }
        let artist = ArtistSummary(id: artistID, name: currentSong.track.artist)
        return {
            router.show(artist)
            dismiss()
        }
    }

    /// Opens one of a song's several artists.
    private var showOneArtistAction: (@MainActor (TrackArtist) -> Void)? {
        guard let router else { return nil }
        return { artist in
            router.show(ArtistSummary(id: artist.id, name: artist.name))
            dismiss()
        }
    }

    private var showAlbumAction: (@MainActor () -> Void)? {
        guard let router, let albumID = currentSong.track.albumId else { return nil }
        let album = AlbumSummary(
            id: albumID,
            title: detail?.albumTitle ?? currentSong.track.album ?? "",
            artist: currentSong.track.artist,
            year: detail?.year,
            artworkURL: currentSong.track.artworkURL
        )
        return {
            router.show(album)
            dismiss()
        }
    }

    var body: some View {
        let connection = accounts.currentMusicConnection
        let request = SongDetailsRequest(
            songID: song.id,
            source: LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection),
            factsGeneration: factsStore?.generation
        )

        SongDetailsContent(
            song: currentSong,
            detail: detail,
            isLoading: isLoading,
            hasError: hasError,
            showArtist: showArtistAction,
            showOneArtist: showOneArtistAction,
            showAlbum: showAlbumAction,
            close: { dismiss() },
            retry: { await load(connection: connection) },
            facts: factsStore?.facts(for: song.id),
            playback: factsStore?.playback(for: song.id),
            match: factsStore?.match(for: song.id),
            lyricsSources: factsStore?.lyricsSources(for: song.id),
            lrclibLyrics: lrclibLyrics,
            supportsLyrics: accounts.musicFeatures.showsLyrics,
            file: file
        )
        .additionNoticeInSheet()
        .sheetShape(phone: [.large], cornerRadius: 36, pad: .form)
        .modifier(SongDetailsTheme(style: style, artworkURL: song.track.artworkURL))
        .task(
            id: PhoneCopyRequest(
                songID: song.id, accountID: accounts.currentAccountId, isKept: CachedSongsIndex.shared.contains(song.id)
            )
        ) {
            // A streamed song's file is kept while the page is open, once all of it has arrived.
            guard let accountID = accounts.currentAccountId else { return phoneCopy = nil }
            let copy = await PhoneCopy.of(song.id, accountId: accountID)
            if !Task.isCancelled { phoneCopy = copy }
        }
        .task(id: request) {
            await load(connection: connection)
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("song-details-first") }
            #endif
        }
        .task(id: accounts.lrclibSong(for: song.track)) {
            keptLrclibLyrics = nil
            guard let lrclibSong = accounts.lrclibSong(for: song.track) else { return }
            keptLrclibLyrics = await LrclibLyrics.shared.timedLyrics(for: lrclibSong)
        }
        .task(id: request) {
            factsStore?.request([song.id])
            await factsStore?.loadSupplemental(for: song.id, includesMatch: true)
        }
        .onChange(of: accounts.currentAccountId) {
            requestID = UUID()
            detail = nil
            dismiss()
        }
    }

    private func load(connection: MusicAccountConnection?) async {
        let request = UUID()
        requestID = request
        detail = nil
        isOfflineDetail = false
        isLoading = true
        hasError = false
        defer {
            if requestID == request { isLoading = false }
        }
        if OfflinePages.isOffline(accounts: accounts) {
            // What the song itself says, rather than an error over a song that is on the phone and plays. Its file is
            // the one on the phone, which can be a smaller copy of the server's.
            let downloads = DownloadManager.shared
            let kept =
                downloads.accountId == accounts.currentAccountId
                ? downloads.downloadedItems.first { $0.id == song.id } : nil
            let size = kept.map(\.bytes).flatMap { $0 > 0 ? $0 : nil }
            let seconds = song.track.duration ?? 0
            isOfflineDetail = true
            detail = SongDetail(
                song: song, albumTitle: song.track.album, year: nil,
                quality: AudioQuality(codec: kept?.container ?? song.track.container, isLossless: false),
                lastPlayed: nil, credits: [], genres: [], tags: [], trackNumber: song.track.trackNumber,
                discNumber: song.track.discNumber, duration: song.track.duration,
                bitrate: size.flatMap { seconds > 0 ? Int(Double($0) * 8 / seconds) : nil }, fileSize: size,
                dateAdded: song.dateAdded
            )
            return
        }
        guard let connection else {
            hasError = true
            return
        }
        do {
            let loaded = try await connection.musicLibrary.songDetail(id: song.id)
            try Task.checkCancellation()
            guard requestID == request else { return }
            detail = loaded
        } catch {
            guard requestID == request, !Task.isCancelled else { return }
            hasError = true
        }
    }
}

private struct PhoneCopyRequest: Hashable {
    let songID: String
    let accountID: UUID?
    let isKept: Bool
}

private struct SongDetailsRequest: Hashable {
    let songID: String
    let source: LibrarySourceID
    let factsGeneration: UUID?
}

struct SongDetailsContent: View {
    let song: LibraryTrack
    let detail: SongDetail?
    var palette: ArtworkPalette? = nil
    let isLoading: Bool
    let hasError: Bool
    let showArtist: (@MainActor () -> Void)?
    var showOneArtist: (@MainActor (TrackArtist) -> Void)?
    let showAlbum: (@MainActor () -> Void)?
    let close: @MainActor () -> Void
    let retry: @MainActor @Sendable () async -> Void
    var facts: ItemFacts? = nil
    var playback: PlaybackFacts? = nil
    var match: AllstarrMatch? = nil
    var lyricsSources: AllstarrLyricsSources? = nil
    var lrclibLyrics: Lyrics? = nil
    var supportsLyrics = true
    /// The song's file on this iPhone, and whether it is the one to describe. Offline the page is drawn from the phone
    /// alone, and plays nobody told are left out.
    var file = SongDetailsFile()
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.secondaryTextOpacity) private var tintedTextOpacity
    @ScaledMetric(relativeTo: .title3) private var statisticSize = 19
    @ScaledMetric(relativeTo: .subheadline) private var rowSize = 14
    @ScaledMetric(relativeTo: .body) private var sourceSize = 16
    @ScaledMetric(relativeTo: .caption2) private var explicitSize = 9
    @ScaledMetric(relativeTo: .caption2) private var explicitHeight = 13

    /// Over the player as strong as on the other sheets in the cover's colors.
    private var secondaryText: DimmedColor { Color.primary.dimmed(tintedTextOpacity ?? 0.65) }
    private var isExplicit: Bool { facts?.explicit ?? song.isExplicit ?? false }
    private var provider: AllstarrProvider? {
        factsStore?.source(for: facts, playback: playback).provider
            ?? SongFormatting.provider(facts: facts, playback: playback)
    }
    /// Whether something plays from the place this page names. The server doesn't always know which service delivers a
    /// song; the page then says where the song was found, and claims no more.
    private var isPlayingFromProvider: Bool {
        guard let playback else { return false }
        return facts?.isExternal != true || playback.provider != nil || playsKeptCopy
    }
    private var audio: AllstarrAudioFacts? {
        file.sound(delivered: playback?.delivered, offered: facts?.audio, detail: detail)
    }
    private var hasSource: Bool {
        guard let facts else { return false }
        // A streamed song without a known service has no place to name. It said "Your library" for one that isn't there.
        return !facts.isExternal || provider != nil || playsKeptCopy
    }
    private var hasQuality: Bool {
        SongFormatting.format(song: song, quality: detail?.quality, audio: audio) != nil
            || !SongFormatting.resolution(detail?.quality, audio: audio).isEmpty
    }
    private var placeholderDetail: SongDetail {
        SongDetail(
            song: song, albumTitle: song.track.album, year: nil,
            quality: AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 44_100),
            lastPlayed: Date(timeIntervalSince1970: 0),
            credits: [Credit(role: "Written by", names: ["Songwriter names"])],
            genres: [], tags: [], releaseDate: Date(timeIntervalSince1970: 0),
            labels: ["Record label"], trackNumber: 5, duration: song.track.duration ?? 210,
            bitrate: 1_411_000, fileSize: 38_200_000, channels: 2,
            dateAdded: Date(timeIntervalSince1970: 0)
        )
    }

    private var sizeAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.9)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if isLoading || hasSource || hasQuality {
                    SongDetailsReveal(isLoading: isLoading, order: 1) {
                        if hasSource {
                            sourceTile(detail?.quality)
                        } else {
                            qualityTile(detail?.quality)
                        }
                    } placeholder: {
                        if facts != nil, !hasSource {
                            qualityTile(placeholderDetail.quality)
                        } else {
                            sourceTile(placeholderDetail.quality)
                        }
                    }
                }
                if let damage = SongDetailsFormatting.damage(
                    facts?.damagedParts ?? [], duration: detail?.duration ?? song.track.duration)
                {
                    damageTile(damage)
                }
                if isLoading || detail != nil {
                    if isLoading || detail.map(hasStatistics) == true {
                        SongDetailsReveal(isLoading: isLoading, order: 2) {
                            if let detail { statistics(detail) }
                        } placeholder: {
                            statistics(placeholderDetail)
                        }
                    }
                    if isLoading || detail.map({ !aboutRows($0).isEmpty }) == true {
                        SongDetailsReveal(isLoading: isLoading, order: 3) {
                            if let detail {
                                metadataCard(title: String(localized: "About this song"), rows: aboutRows(detail))
                            }
                        } placeholder: {
                            metadataCard(
                                title: String(localized: "About this song"),
                                rows: Array(aboutRows(placeholderDetail).prefix(4))
                            )
                        }
                    }
                    if isLoading || detail.map({ !creditRows($0).isEmpty }) == true {
                        SongDetailsReveal(isLoading: isLoading, order: 4) {
                            if let detail {
                                metadataCard(title: String(localized: "Lyrics & credits"), rows: creditRows(detail))
                            }
                        } placeholder: {
                            metadataCard(title: String(localized: "Lyrics & credits"), rows: placeholderCreditRows)
                        }
                    }
                } else if hasError {
                    errorState
                }
                AllstarrFixActions(
                    track: song.track, presentation: .songDetails, color: .primary, background: Color(.systemBackground)
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 18)
            .phoneLandscapeReadingWidth()
            .animation(sizeAnimation, value: isLoading)
            .animation(sizeAnimation, value: detail)
            .animation(sizeAnimation, value: song)
            .animation(sizeAnimation, value: facts)
            .animation(sizeAnimation, value: playback)
            .animation(sizeAnimation, value: file)
            .animation(sizeAnimation, value: match)
            .animation(sizeAnimation, value: lyricsSources)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(.primary)
        .overlay(alignment: .topLeading) {
            if isLoading {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel("Loading song details")
            }
        }
        .accessibilityIdentifier("songDetails")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 0) {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
            layout {
                ArtworkImage(url: song.track.artworkURL, item: song.track.coverItem, cornerRadius: SongbirdRadius.cover)
                    .frame(width: 76, height: 76)
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 8)
                    .accessibilityHidden(true)
                SongDetailsReveal(isLoading: isLoading, order: 0, redactsPlaceholder: false) {
                    headerMetadata(isPlaceholder: false)
                } placeholder: {
                    headerMetadata(isPlaceholder: true)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            SheetCloseButton(spokenLabel: String(localized: "Close song details"), close: close)
        }
    }

    private func headerMetadata(isPlaceholder: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(MediaTitleFormatting.song(song.track.title))
                    .font(.title3.weight(.heavy))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                if isExplicit {
                    explicitBadge
                        .fixedSize()
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                isExplicit
                    ? String(localized: "\(MediaTitleFormatting.song(song.track.title)), Explicit")
                    : MediaTitleFormatting.song(song.track.title)
            )
            .accessibilityAddTraits(.isHeader)
            // The artist's link reaches up over the title for the finger, and was read before it.
            .accessibilitySortPriority(1)

            if !song.track.artist.isEmpty {
                metadataLink(
                    MediaTitleFormatting.artist(song.track.artist),
                    label: String(localized: "Go to artist, \(MediaTitleFormatting.artist(song.track.artist))"),
                    action: showArtist, choices: artistChoices, reachesUp: true
                )
                .font(.subheadline)
                .foregroundStyle(.primary.opacity(0.85))
            }
            albumLine(isPlaceholder: isPlaceholder)
            genreChips(isPlaceholder: isPlaceholder)
        }
    }

    private var explicitBadge: some View {
        Text("E")
            .font(.system(size: explicitSize, weight: .bold))
            .foregroundStyle(Color(.systemBackground))
            .padding(.horizontal, 3)
            .frame(minHeight: explicitHeight)
            .background(.primary.opacity(0.85), in: .rect(cornerRadius: 3))
    }

    @ViewBuilder
    private func albumLine(isPlaceholder: Bool) -> some View {
        let album = detail?.albumTitle ?? song.track.album
        let year = isPlaceholder ? "2000" : detail?.year.map { $0.formatted(.number.grouping(.never)) }
        if let album {
            let album = MediaTitleFormatting.album(album)
            let link = metadataLink(
                album, label: String(localized: "Go to album, \(album)"), action: showAlbum, reachesUp: false)
            let yearText = { (year: String) in
                Text(year)
                    .redacted(reason: isPlaceholder ? .placeholder : [])
                    .accessibilityHidden(isPlaceholder)
            }
            // Beside a name of two lines the year stood off at the right, belonging to neither of them.
            ViewThatFits(in: .horizontal) {
                if !dynamicTypeSize.isAccessibilitySize {
                    HStack(spacing: 4) {
                        link
                        if let year { yearText("· \(year)") }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    link
                    if let year { yearText(year) }
                }
            }
            .font(.footnote)
            .foregroundStyle(secondaryText)
        } else if let year {
            Text(year)
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .redacted(reason: isPlaceholder ? .placeholder : [])
                .accessibilityHidden(isPlaceholder)
        }
    }

    @ViewBuilder
    private func genreChips(isPlaceholder: Bool) -> some View {
        if isPlaceholder {
            HStack(spacing: 6) {
                genreChip("Genre").lineLimit(1)
                genreChip("Genre").lineLimit(1)
            }
            .padding(.top, 4)
            .redacted(reason: .placeholder)
            .accessibilityHidden(true)
        } else if let genres = detail?.genres, !genres.isEmpty {
            SongTagLayout {
                ForEach(Array(genres.compactMap(MediaTitleFormatting.shownGenre).enumerated()), id: \.offset) {
                    _, genre in
                    genreChip(genre)
                }
            }
            .padding(.top, 4)
        }
    }

    private func genreChip(_ genre: String) -> some View {
        Text(genre)
            .font(.caption2.bold())
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(.primary.opacity(0.14), in: .capsule)
    }

    private struct ArtistChoice {
        let name: String
        let open: @MainActor () -> Void
    }

    /// Each artist of a song by several.
    private var artistChoices: [ArtistChoice] {
        guard let showOneArtist else { return [] }
        return (song.track.artists ?? []).map { artist in
            ArtistChoice(name: MediaTitleFormatting.artist(artist.name)) { showOneArtist(artist) }
        }
    }

    /// A finger gets 44 points or more without opening a gap between the lines. The artist's and the album's line stand
    /// close together, so each reaches away from the other: reaching both ways, the album's lay over the lower half of
    /// the artist's name, and a tap there opened the album.
    @ViewBuilder
    private func metadataLink(
        _ text: String, label: String, action: (@MainActor () -> Void)?, choices: [ArtistChoice] = [], reachesUp: Bool
    ) -> some View {
        if action != nil || !choices.isEmpty {
            let reach = EdgeInsets(top: reachesUp ? 27 : 1, leading: 0, bottom: reachesUp ? 1 : 27, trailing: 0)
            let line = Text(verbatim: "\(text) ›")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 44, alignment: .leading)
                .padding(reach)
                .contentShape(.rect)
            Group {
                if choices.isEmpty {
                    Button(action: action ?? {}) { line }
                } else {
                    Menu {
                        ForEach(choices, id: \.name) { choice in Button(choice.name, action: choice.open) }
                    } label: {
                        line
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .padding(EdgeInsets(top: -reach.top, leading: 0, bottom: -reach.bottom, trailing: 0))
        } else {
            Text(text)
        }
    }

    /// allstarr holds its own copy of a service's song and plays that, so allstarr is the source.
    private var playsKeptCopy: Bool { facts?.isExternal == true && facts?.keep.state == .kept }

    /// "saved on your server · first from Deezer"
    private var keptCopyDescription: String {
        guard let name = provider?.name else { return String(localized: "saved on your server") }
        return String(localized: "saved on your server · first from \(name)")
    }

    private func sourceTile(_ quality: AudioQuality?) -> some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Group {
                if playsKeptCopy {
                    SongProviderIcon(
                        provider: DetailServicesRow.serviceProvider(id: "allstarr", name: "allstarr"), size: 40)
                } else if let provider {
                    SongProviderIcon(provider: provider, size: 40)
                } else {
                    Image(systemName: "music.note.house")
                        .font(.body)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(width: 36, height: 36)
                        .background(.primary.opacity(0.14), in: .circle)
                }
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                // Opened on any other song, nothing plays from there.
                Text(isPlayingFromProvider ? String(localized: "Playing from") : String(localized: "Source"))
                    .font(.caption)
                    .foregroundStyle(secondaryText)
                Text(
                    playsKeptCopy
                        ? "allstarr"
                        : facts?.isExternal == true ? provider?.name ?? "" : String(localized: "Your library")
                )
                .font(.system(size: sourceSize, weight: .bold))
                if let caption = playsKeptCopy
                    ? keptCopyDescription
                    : facts?.isExternal == true
                        ? SongFormatting.sourceDescription(facts: facts, playback: playback)
                        : String(localized: "Your server")
                {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(secondaryText)
                }
            }
            // A caption that wraps ("saved on your server · first from Deezer") keeps its lines at the left edge;
            // the sheet's centered alignment set its second line in the middle.
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            qualityBadge(quality)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(cardBackground)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func qualityBadge(_ quality: AudioQuality?) -> some View {
        let format = SongFormatting.format(song: song, quality: quality, audio: audio)
        let resolution = SongFormatting.resolution(quality, audio: audio)
        if format != nil || !resolution.isEmpty {
            VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
                if let format {
                    formatBadge(format)
                }
                if !resolution.isEmpty {
                    Text(resolution)
                        .font(.caption)
                        .foregroundStyle(secondaryText)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }

    private func formatBadge(_ format: String) -> some View {
        Text(format)
            .font(.caption2.weight(.heavy))
            .foregroundStyle(Color(.systemBackground))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.primary.opacity(0.9), in: .rect(cornerRadius: SongbirdRadius.mark))
    }

    @ViewBuilder
    private func qualityTile(_ quality: AudioQuality?) -> some View {
        let format = SongFormatting.format(song: song, quality: quality, audio: audio)
        let resolution = SongFormatting.resolution(quality, audio: audio)
        if format != nil || !resolution.isEmpty {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                if let format { formatBadge(format) }
                if !resolution.isEmpty {
                    Text(resolution)
                        .font(.caption)
                        .foregroundStyle(secondaryText)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(cardBackground)
            .accessibilityElement(children: .combine)
        }
    }

    private func damageTile(_ description: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.slash")
                .font(.body)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 36, height: 36)
                .background(.primary.opacity(0.14), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Damaged file")
                    .font(.subheadline.bold())
                Text(description)
                    .font(.caption)
                    .foregroundStyle(secondaryText)
            }
            .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(cardBackground)
        .accessibilityElement(children: .combine)
    }

    /// Nil where nobody has said. A song read from the phone alone carries a zero for plays it never heard of.
    private var shownPlayCount: Int? {
        let count = song.shownPlayCount(factsStore)
        return file.isOffline && count == 0 ? nil : count
    }

    private func lastPlayed(_ detail: SongDetail) -> Date? {
        guard let factsStore else { return detail.lastPlayed }
        return factsStore.lastPlayedAt(for: song.id, fallback: detail.lastPlayed)
    }

    /// Three dashes say nothing.
    private func hasStatistics(_ detail: SongDetail) -> Bool {
        !file.isOffline || shownPlayCount != nil || lastPlayed(detail) != nil || detail.dateAdded != nil
    }

    private func statistics(_ detail: SongDetail) -> some View {
        let playCount = shownPlayCount
        let lastPlayed = lastPlayed(detail)
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return layout {
            statistic(
                playCount?.formatted() ?? "—",
                label: playCount == 1 ? String(localized: "play") : String(localized: "plays"))
            statistic(
                lastPlayed.map(shortDate)
                    ?? (playCount == 0
                        ? String(localized: "Never", comment: "The listener has never played the song.") : "—"),
                label: String(localized: "last played")
            )
            .accessibilityLabel("Last played")
            .accessibilityValue(
                lastPlayed.map(fullDate)
                    ?? (playCount == 0 ? String(localized: "Never") : String(localized: "Unknown")))
            if facts?.isExternal == true, match != nil || facts?.match != nil {
                let value = matchValue
                statistic(
                    value.text,
                    label: String(localized: "Match", comment: "Confidence that this is the correct recording.")
                )
                .accessibilityLabel("Recording match")
                .accessibilityValue(value.accessibility)
            } else {
                statistic(detail.dateAdded.map(shortDate) ?? "—", label: String(localized: "added"))
                    .accessibilityLabel("Added to library")
                    .accessibilityValue(detail.dateAdded.map(fullDate) ?? String(localized: "Unknown"))
            }
        }
        // As tall as the tallest tile, which the others then fill.
        .fixedSize(horizontal: false, vertical: true)
    }

    private var matchValue: (text: String, accessibility: String) {
        let confidence = [match?.confidence, facts?.match?.confidence]
            .compactMap { $0 }
            .first { SongFormatting.confidence($0) != nil }
        let sameProvider = provider.map { !$0.id.isEmpty && $0.id == match?.current?.provider.id } ?? false
        let isAcceptedSource =
            match?.state == "accepted"
            && (match?.confidence == nil || match?.confidence == 0) && sameProvider
        let isSameSong =
            confidence.map { ($0 * 100).rounded() == 100 } == true
            && match?.current?.reasons.contains("same_song") == true
        if isAcceptedSource || isSameSong {
            return (String(localized: "Exact"), String(localized: "Exact match"))
        }
        let value = SongFormatting.confidence(confidence) ?? "—"
        return (value, value)
    }

    private func statistic(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: statisticSize, weight: .heavy))
                .monospacedDigit()
                // "May 2025" is a little wider than a third of the page: wrapped, its tile stood taller than the others.
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption)
                .foregroundStyle(secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(cardBackground)
        .accessibilityElement(children: .combine)
    }

    private func aboutRows(_ detail: SongDetail) -> [SongDetailsRow] {
        var rows: [SongDetailsRow] = []
        func append(_ label: String, _ value: String?, accessibilityValue: String? = nil) {
            guard let value = SongDetailsFormatting.nonempty(value) else { return }
            rows.append(SongDetailsRow(label: label, value: value, accessibilityValue: accessibilityValue))
        }
        let release =
            detail.releaseDate.map { releaseDate($0) }
            ?? detail.year.map { $0.formatted(.number.grouping(.never)) }
        append(
            String(localized: "Released"), release,
            accessibilityValue: detail.releaseDate.map { releaseDate($0, accessibility: true) })
        append(String(localized: "Label"), AlbumFormatting.realLabels(detail.labels).joined(separator: " · "))
        let hasTrackNumber = (detail.trackNumber ?? song.track.trackNumber).map { $0 > 0 } == true
        append(
            hasTrackNumber ? String(localized: "Track") : String(localized: "Length"),
            SongDetailsFormatting.track(detail, fallback: song.track))
        append(
            String(localized: "File"),
            SongDetailsFormatting.file(
                file.filled(detail, duration: detail.duration ?? song.track.duration),
                badge: SongFormatting.format(song: song, quality: detail.quality, audio: audio)))
        append(String(localized: "Loudness"), detail.loudness.flatMap(SongDetailsFormatting.loudness))
        append(String(localized: "ISRC"), SongDetailsFormatting.nonempty(facts?.isrc) ?? detail.isrc)
        return rows
    }

    private func creditRows(_ detail: SongDetail) -> [SongDetailsRow] {
        var rows: [SongDetailsRow] = []
        if supportsLyrics,
            let lyrics = SongDetailsFormatting.lyrics(facts: facts, sources: lyricsSources)
                ?? lrclibLyrics.map(SongDetailsFormatting.lyrics)
        {
            rows.append(SongDetailsRow(label: String(localized: "Lyrics"), value: lyrics))
        }
        rows += detail.groupedCredits.map {
            SongDetailsRow(label: $0.role, value: $0.names.joined(separator: ", "))
        }
        return rows
    }

    private var placeholderCreditRows: [SongDetailsRow] {
        var rows: [SongDetailsRow] = []
        let lyrics = SongDetailsFormatting.lyrics(facts: facts, sources: lyricsSources)
        if supportsLyrics, lyrics != nil || (facts == nil && lyricsSources == nil) {
            rows.append(
                SongDetailsRow(
                    label: String(localized: "Lyrics"), value: lyrics ?? String(localized: "Word-timed · Your server")
                ))
        }
        rows += placeholderDetail.groupedCredits.map {
            SongDetailsRow(label: $0.role, value: $0.names.joined(separator: ", "))
        }
        return rows
    }

    @ViewBuilder
    private func metadataCard(title: String, rows: [SongDetailsRow]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.footnote.bold())
                    .foregroundStyle(secondaryText)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        metadataRow(row)
                        if index < rows.count - 1 {
                            Rectangle()
                                .fill(.primary.opacity(0.1))
                                .frame(height: 0.5)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 2)
                .background(cardBackground)
            }
        }
    }

    private func metadataRow(_ row: SongDetailsRow) -> some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            Text(row.label)
                .foregroundStyle(secondaryText)
            Text(row.value)
                .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
        }
        .font(.system(size: rowSize))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.label), \(row.accessibilityValue ?? row.value)")
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: SongbirdRadius.card)
            .fill(.primary.opacity(0.08))
            .overlay {
                RoundedRectangle(cornerRadius: SongbirdRadius.card)
                    .strokeBorder(.primary.opacity(0.14), lineWidth: 0.5)
            }
    }

    /// "Dec 21" this year, "Mar 2024" before it: without the year a song added long ago looked new.
    private func shortDate(_ date: Date) -> String {
        let month = Date.FormatStyle.dateTime.month(.abbreviated).locale(locale)
        let isThisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(isThisYear ? month.day() : month.year())
    }

    private func fullDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.wide).day().year().locale(locale))
    }

    private func releaseDate(_ date: Date, accessibility: Bool = false) -> String {
        var style = Date.FormatStyle.dateTime
            .month(accessibility ? .wide : .abbreviated).day().year().locale(locale)
        // Release dates are calendar dates encoded at midnight UTC.
        style.timeZone = .gmt
        return date.formatted(style)
    }

    private var errorState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Couldn't load song details")
                .font(.subheadline)
                .foregroundStyle(secondaryText)
            Button {
                Task { await retry() }
            } label: {
                Text("Try Again")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Try loading song details again")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(cardBackground)
    }
}

/// Over the player the sheet takes the song's colors, as every other sheet there does; elsewhere it uses the system's own
/// background and color scheme.
struct SongDetailsTheme: ViewModifier {
    let style: SongDetailsStyle
    let artworkURL: URL?

    func body(content: Content) -> some View {
        switch style {
        case .nowPlaying:
            content.modifier(SongTintedTheme(artworkURL: artworkURL))
        case .app:
            content
        }
    }
}

private struct SongDetailsRow {
    let label: String
    let value: String
    var accessibilityValue: String? = nil
}

private struct SongDetailsReveal<Content: View, Placeholder: View>: View {
    let isLoading: Bool
    let order: Int
    let redactsPlaceholder: Bool
    let content: Content
    let placeholder: Placeholder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        isLoading: Bool, order: Int, redactsPlaceholder: Bool = true,
        @ViewBuilder content: () -> Content, @ViewBuilder placeholder: () -> Placeholder
    ) {
        self.isLoading = isLoading
        self.order = order
        self.redactsPlaceholder = redactsPlaceholder
        self.content = content()
        self.placeholder = placeholder()
    }

    // The same rise and stagger as every other placeholder handing over to content.
    private var timing: PlaceholderRevealTiming { .standard }
    private var delay: Double { timing.delay(slot: order, reduceMotion: reduceMotion) }
    private var fadeAnimation: Animation {
        reduceMotion ? .easeInOut(duration: timing.fadeDuration) : .smooth(duration: timing.rowDuration).delay(delay)
    }

    var body: some View {
        SongDetailsRevealLayout(progress: isLoading ? 0 : 1) {
            VStack(alignment: .leading, spacing: 0) { placeholder }
                .redacted(reason: redactsPlaceholder ? .placeholder : [])
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(isLoading ? 1 : 0)
                .animation(fadeAnimation, value: isLoading)
                .allowsHitTesting(isLoading && !redactsPlaceholder)
                .accessibilityHidden(!isLoading || redactsPlaceholder)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(isLoading ? 0 : 1)
                .offset(y: isLoading ? timing.rise(reduceMotion: reduceMotion) : 0)
                .animation(fadeAnimation, value: isLoading)
                .allowsHitTesting(!isLoading)
                .accessibilityHidden(isLoading)
        }
        .animation(
            reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.9).delay(delay),
            value: isLoading
        )
        .transition(.opacity.animation(fadeAnimation))
    }
}

private struct SongDetailsRevealLayout: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposal = ProposedViewSize(width: proposal.width, height: nil)
        let placeholder = subviews[0].sizeThatFits(proposal)
        let content = subviews[1].sizeThatFits(proposal)
        // Hidden layers must not reserve their height after the real content has arrived.
        return CGSize(
            width: max(placeholder.width, content.width),
            height: max(0, placeholder.height + (content.height - placeholder.height) * progress)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(
                at: bounds.origin, anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: nil)
            )
        }
    }
}

private enum SongDetailsFormatting {
    static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    static func track(_ detail: SongDetail, fallback: PlayableTrack) -> String? {
        var parts: [String] = []
        if let number = detail.trackNumber ?? fallback.trackNumber, number > 0 {
            if let count = detail.trackCount, count >= number {
                parts.append(String(localized: "\(number) of \(count)"))
            } else {
                parts.append(String(localized: "Track \(number)"))
            }
        }
        if let count = detail.discCount, count > 1,
            let number = detail.discNumber ?? fallback.discNumber, number > 0
        {
            parts.append(String(localized: "Disc \(number)"))
        }
        if let duration = detail.duration ?? fallback.duration,
            duration.isFinite, duration >= 0, duration < Double(Int.max)
        {
            parts.append(Duration.seconds(Int(duration)).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1))))
        }
        return nonempty(parts.joined(separator: " · "))
    }

    /// Where a damaged file can't be played, for a listener who wonders why the song jumped.
    static func damage(_ parts: [ClosedRange<TimeInterval>], duration: TimeInterval?) -> String? {
        guard let first = parts.first else { return nil }
        func time(_ seconds: TimeInterval) -> String {
            Duration.seconds(Int(seconds)).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
        }
        guard parts.count == 1 else {
            return String(localized: "\(parts.count) parts can't be played, the first at \(time(first.lowerBound))")
        }
        if let duration, duration > 0, first.upperBound >= duration - 1 {
            return String(localized: "The song stops early, at \(time(first.lowerBound))")
        }
        return String(
            localized: "Can't be played from \(time(first.lowerBound)) to \(time(first.upperBound.rounded(.up)))")
    }

    /// The server's own file. The badge above says what was sent of it, which can be a smaller copy: then the file
    /// begins with its format, or "AAC" stood over the bitrate and size of a lossless file.
    static func file(_ detail: SongDetail, badge: String? = nil) -> String? {
        var parts: [String] = []
        if let badge, let codec = nonempty(detail.quality.codec)?.uppercased(), codec != badge { parts.append(codec) }
        if let bitrate = detail.bitrate, bitrate > 0 {
            parts.append(
                String(localized: "\((Double(bitrate) / 1_000).formatted(.number.precision(.fractionLength(0)))) kbps"))
        }
        if let size = detail.fileSize, size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        switch detail.channels {
        case 1: parts.append(String(localized: "Mono"))
        case 2: parts.append(String(localized: "Stereo"))
        case 6: parts.append("5.1")
        case 8: parts.append("7.1")
        case let count? where count > 0: parts.append(String(localized: "^[\(count) channel](inflect: true)"))
        default: break
        }
        return nonempty(parts.joined(separator: " · "))
    }

    static func loudness(_ loudness: SongDetail.Loudness) -> String? {
        let value: Float
        switch loudness {
        case .gain(let gain): value = gain
        case .lufs(let lufs): value = lufs
        }
        guard value.isFinite else { return nil }
        let number = value.formatted(.number.precision(.fractionLength(1)).grouping(.never))
            .replacingOccurrences(of: "-", with: "−")
        switch loudness {
        case .gain: return String(localized: "\(number) dB gain")
        case .lufs: return String(localized: "\(number) LUFS")
        }
    }

    static func lyrics(_ lyrics: Lyrics) -> String {
        let timing =
            switch lyrics.timing {
            case .word: String(localized: "Word-timed")
            case .line: String(localized: "Line-timed")
            case .plain: String(localized: "Plain")
            }
        return [timing, lyrics.sourceName].compactMap { $0 }.joined(separator: " · ")
    }

    static func lyrics(facts: ItemFacts?, sources: AllstarrLyricsSources?) -> String? {
        let chosen = sources?.chosen.flatMap { chosen in sources?.sources.first { $0.id == chosen.sourceId } }
        guard facts?.lyrics.available == true || nonempty(chosen?.preview) != nil else { return nil }
        var parts: [String] = []
        switch facts?.lyrics.format ?? chosen?.format {
        case .word: parts.append(String(localized: "Word-timed"))
        case .line: parts.append(String(localized: "Line-timed"))
        case .plain: parts.append(String(localized: "Plain"))
        case nil: break
        }
        if let source = nonempty(facts?.lyrics.source) ?? nonempty(sources?.chosen?.sourceId) {
            let name = AllstarrPresentation.lyricsProviderName(source)
            let providerID = source.split(separator: ":", maxSplits: 1).first.map(String.init) ?? source
            switch providerID.lowercased() {
            case "lrclib", "lrcmux", "lrc.red", "lrcred", "server", "backend", "library", "genius": parts.append(name)
            case "local", "embedded": parts.append(String(localized: "Your server"))
            default:
                let words =
                    name
                    .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
                    .replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression)
                // A name with capitals of its own is the server's spelling; a bare id gets them here.
                parts.append(words == words.lowercased() ? words.capitalized : words)
            }
        }
        return nonempty(parts.joined(separator: " · ")) ?? String(localized: "Available")
    }
}

private struct SongTagLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrangement(width: bounds.width, subviews: subviews).frames
        for (index, frame) in frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let availableWidth = max(0, width ?? .greatestFiniteMagnitude)
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = subview.sizeThatFits(ProposedViewSize(width: min(ideal.width, availableWidth), height: nil))
            if x > 0 && x + size.width > availableWidth {
                x = 0
                y += rowHeight + 6
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + 6
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: width ?? usedWidth, height: y + rowHeight), frames)
    }
}

private struct SongDetailsMetadataPreview: View {
    var isLoading = false
    var genres = ["Pop", "R&B"]
    var provider: AllstarrProvider? = nil
    var match: AllstarrMatch? = nil
    var damagedParts: [ClosedRange<TimeInterval>] = []

    private let song = LibraryTrack(
        track: PlayableTrack(
            id: "northbound", title: "Northbound", artist: "Juno Reyes", artistId: "juno",
            album: "Open Roads", albumId: "open-roads", trackNumber: 5, duration: 210, container: "flac"
        ),
        playCount: 4, isExplicit: true
    )

    var body: some View {
        let detail = SongDetail(
            song: song, albumTitle: "Open Roads", year: 2021,
            quality: AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 44_100),
            lastPlayed: Date(timeIntervalSince1970: 1_793_750_400),
            credits: [Credit(role: "Composer", names: ["Juno Reyes", "Ada Mirren"])],
            genres: genres, tags: [], releaseDate: Date(timeIntervalSince1970: 1_624_579_200),
            labels: ["North Star", "Open Roads"], trackNumber: 5, trackCount: 19,
            duration: 210, bitrate: 1_411_000, fileSize: 38_200_000, channels: 2,
            loudness: .gain(-6.1), dateAdded: Date(timeIntervalSince1970: 1_791_763_200),
            isrc: "USRC12101543"
        )
        let facts = ItemFacts(
            id: song.id, isExternal: provider != nil, canonicalRecordingId: nil, isrc: nil, provider: provider,
            audio: nil, explicit: true, saved: true, keep: .init(state: .none, progress: nil),
            match: match.map { .init(state: $0.state, confidence: $0.confidence, authority: $0.authority) },
            lyrics: .init(available: true, format: .word, source: "lrclib"),
            damagedParts: damagedParts
        )
        SongDetailsContent(
            song: song, detail: isLoading ? nil : detail, isLoading: isLoading, hasError: false,
            showArtist: {}, showAlbum: {}, close: {}, retry: {}, facts: facts, match: match
        )
        .modifier(SongDetailsTheme(style: .nowPlaying, artworkURL: nil))
    }
}

private struct SongDetailsLoadingPreview: View {
    @State private var isLoading = true

    var body: some View {
        SongDetailsMetadataPreview(isLoading: isLoading, genres: ["Pop", "R&B", "Alternative", "Electronic"])
            .task {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                isLoading = false
            }
    }
}

private struct SongDetailsMatchPreview: View {
    let confidence: Double?
    var reasons: [String] = []

    var body: some View {
        let provider = AllstarrProvider(id: "orbit", name: "Orbit", iconURL: nil)
        let current = AllstarrMatchCandidate(
            id: "catalog-song", title: "Northbound", artist: "Juno Reyes", album: "Open Roads",
            duration: 210, isrc: nil, provider: provider, isExternal: true,
            confidence: confidence, reasons: reasons
        )
        let match = AllstarrMatch(
            state: "accepted", confidence: confidence, authority: "server",
            current: current, candidates: [], revision: "preview"
        )
        SongDetailsMetadataPreview(provider: provider, match: match)
    }
}

#Preview("Song Details · Metadata") {
    SongDetailsMetadataPreview()
}

#Preview("Song Details · Damaged file") {
    SongDetailsMetadataPreview(damagedParts: [21.18...29.91])
}

#Preview("Song Details · Metadata loading") {
    SongDetailsMetadataPreview(isLoading: true)
}

#Preview("Song Details · Load animation") {
    SongDetailsLoadingPreview()
}

#Preview("Song Details · Exact catalog match") {
    SongDetailsMatchPreview(confidence: nil)
}

#Preview("Song Details · Exact recording match") {
    SongDetailsMatchPreview(confidence: 1, reasons: ["same_song"])
}

#Preview("Song Details · Metadata accessibility") {
    SongDetailsMetadataPreview()
        .dynamicTypeSize(.accessibility5)
}
