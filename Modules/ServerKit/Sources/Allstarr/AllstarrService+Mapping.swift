import AllstarrAPI
import SongbirdModels
import Foundation
import LyricsKit

/// Version candidates, the effective choice, and the revision required for selection writes.
public struct AllstarrLyricsVersionSources: Hashable, Sendable {
    /// Candidates in provider order, with each provider's best match first.
    public let sources: [AllstarrLyricsVersionSource]
    /// The source currently in use, including inherited and automatic choices.
    public let chosen: AllstarrLyricsChosen?
    /// Both selection layers, retained unchanged for the next write.
    public let revision: AllstarrLyricsRevision
    /// Full lyrics that came with the list, by version identifier. Older servers send none.
    public let lyrics: [String: Lyrics]

    /// Versions whose lyrics still need a request each: ready ones the list came without. Pending and
    /// unavailable versions have nothing to fetch yet.
    public var idsNeedingLyrics: [String] {
        sources.filter { $0.state != .pending && $0.state != .unavailable && lyrics[$0.id] == nil }.map(\.id)
    }
}

/// Labels for comparing lyrics candidates in the server's provider order.
public enum AllstarrLyricsVersionLabels {
    /// Adds a provider-local ordinal only when that provider returned several versions.
    public static func title(providerName: String, version: Int, count: Int) -> String {
        count > 1 ? "\(providerName) · \(version) of \(count)" : providerName
    }

    /// Describes the recording and its length, highlighting a match within two seconds.
    public static func detail(title: String?, album: String?, duration: TimeInterval?, songDuration: TimeInterval?) -> String {
        let duration = duration.flatMap { $0.isFinite && $0 >= 0 && $0 < Double(Int.max) ? $0 : nil }
        let length = duration.map { value in
            let seconds = Int(value)
            return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
        }
        if let duration, let length, let songDuration, songDuration.isFinite, songDuration >= 0, abs(duration - songDuration) <= 2 {
            return "Same length as your song · \(length)"
        }
        let recording = nonempty(title) ?? nonempty(album)
        return [recording, length].compactMap { $0 }.joined(separator: " · ")
    }

    private static func nonempty(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

extension AllstarrService {
    func resourceURL(_ path: String?) -> URL? {
        let url = connection.allstarrResourceURL(path)
        // A library item's cover among these names its version, as the library's own answers do (`CoverVersions`).
        if let url { CoverVersions.shared.note(url) }
        return url
    }

    func provider(_ value: Components.Schemas.ItemDetailsProvider) -> AllstarrProvider {
        AllstarrProvider(id: value.id, name: value.name, iconURL: resourceURL(value.iconUrl), glyphURL: resourceURL(value.glyphUrl))
    }

    func itemFacts(_ value: Components.Schemas.ItemDetails) -> ItemFacts {
        ItemFacts(
            id: value.id, isExternal: value.isExternal, canonicalRecordingId: value.canonicalRecordingId, isrc: value.isrc,
            provider: value.provider.map(provider),
            audio: value.audio.map {
                AllstarrAudioFacts(codec: $0.codec, bitDepth: $0.bitDepth.map(Int.init), sampleRate: $0.sampleRate.map(Int.init), bitrate: $0.bitrate.map(Int.init))
            },
            explicit: value.explicit, saved: value.saved,
            keep: .init(state: AllstarrKeepState(rawValue: value.keep.state) ?? .none, progress: value.keep.progress),
            match: value.match.map { .init(state: $0.state, confidence: $0.confidence, authority: $0.authority) },
            lyrics: .init(available: value.lyrics.available, format: value.lyrics.format.flatMap(AllstarrLyricsFormat.init(rawValue:)), source: value.lyrics.source),
            playCount: value.playCount.flatMap(Int.init(exactly:)), lastPlayedAt: value.lastPlayedAt
        )
    }

    func playbackFacts(_ value: Components.Schemas.ClientPlayback) -> PlaybackFacts {
        PlaybackFacts(
            provider: value.provider.map(provider), accountScope: value.accountScope?.rawValue, cached: value.cached,
            delivered: value.delivered.map {
                AllstarrAudioFacts(format: $0.format, codec: $0.codec, bitDepth: $0.bitDepth.map(Int.init), sampleRate: $0.sampleRate.map(Int.init), bitrate: $0.bitrate.map(Int.init))
            },
            routeReason: value.routeReason, itemId: value.itemId, startedAt: value.startedAt
        )
    }

    func richLyrics(_ value: Components.Schemas.RichLyrics) -> Lyrics? {
        func nonempty(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        let timing = Lyrics.Timing(rawValue: value.format)
            ?? (value.lines.contains { !$0.words.isEmpty } ? .word : (value.lines.contains { $0.startMs != nil } ? .line : .plain))
        let lyrics = LyricsParser.rich(
            lines: value.lines.map { line in
                LyricsParser.RichLine(
                    startMs: line.startMs,
                    endMs: line.endMs,
                    text: line.text,
                    part: line.part == "background" ? .background : .lead,
                    singer: nonempty(line.singer) ?? nonempty(line.voice),
                    words: line.words.map { LyricsParser.RichWord(startMs: $0.startMs, endMs: $0.endMs, text: $0.text) }
                )
            },
            timing: timing,
            sourceName: nonempty(value.source.name) ?? "your server"
        )
        return lyrics.lines.contains { nonempty($0.text) != nil } ? lyrics : nil
    }

    func lyricsRevision(_ value: Components.Schemas.ClientLyricsRevision) -> AllstarrLyricsRevision {
        AllstarrLyricsRevision(
            personal: value.personal.map { .init(id: $0.id, revision: $0.revision) },
            household: value.household.map { .init(id: $0.id, revision: $0.revision) }
        )
    }

    func lyricsRevision(_ value: AllstarrLyricsRevision) -> Components.Schemas.ClientLyricsRevision {
        .init(
            personal: value.personal.map { .init(id: $0.id, revision: $0.revision) },
            household: value.household.map { .init(id: $0.id, revision: $0.revision) }
        )
    }

    func lyricsChosen(_ value: Components.Schemas.ClientLyricsChosen) -> AllstarrLyricsChosen {
        .init(sourceId: value.sourceId, layer: value.layer)
    }

    func lyricsSources(_ value: Components.Schemas.ClientLyricsSources) -> AllstarrLyricsSources {
        AllstarrLyricsSources(
            sources: value.sources.map {
                .init(
                    id: $0.sourceId, format: $0.format.flatMap(AllstarrLyricsFormat.init(rawValue:)), preview: $0.preview,
                    score: $0.score, rank: $0.rank.map(Int.init), reasons: $0.reasons
                )
            },
            chosen: value.chosen.map(lyricsChosen), revision: lyricsRevision(value.revision)
        )
    }

    func lyricsVersionSources(_ value: Components.Schemas.ClientLyricsSources) -> AllstarrLyricsVersionSources {
        AllstarrLyricsVersionSources(
            sources: value.sources.map {
                AllstarrLyricsVersionSource(
                    id: $0.sourceId, format: $0.format.flatMap(AllstarrLyricsFormat.init(rawValue:)), preview: $0.preview,
                    providerId: $0.providerId, providerName: $0.providerName,
                    title: $0.title, artist: $0.artist, album: $0.album,
                    duration: $0.durationMs.map { Double($0) / 1_000 },
                    score: $0.score, rank: $0.rank.map(Int.init), reasons: $0.reasons,
                    state: $0.state.flatMap(AllstarrLyricsSourceState.init(rawValue:))
                )
            },
            chosen: value.chosen.map(lyricsChosen), revision: lyricsRevision(value.revision),
            lyrics: Dictionary(
                value.sources.compactMap { source in source.lyrics.flatMap(richLyrics).map { (source.sourceId, $0) } },
                uniquingKeysWith: { first, _ in first }
            )
        )
    }

    func lyricsSelection(_ value: Components.Schemas.ClientLyricsSelection) -> AllstarrLyricsSources {
        AllstarrLyricsSources(sources: [], chosen: value.chosen.map(lyricsChosen), revision: lyricsRevision(value.revision))
    }

    func matchCandidate(_ value: Components.Schemas.ClientMatchCandidate) -> AllstarrMatchCandidate {
        AllstarrMatchCandidate(
            id: value.candidateId, title: value.title, artist: value.artist, album: value.album,
            duration: value.durationMs.map { Double($0) / 1_000 }, isrc: value.isrc,
            provider: provider(value.provider), isExternal: value.isExternal, confidence: value.confidence, reasons: value.reasons
        )
    }

    func matchFacts(_ value: Components.Schemas.ClientItemMatch) -> AllstarrMatch {
        AllstarrMatch(
            state: value.state, confidence: value.confidence, authority: value.authority,
            current: value.current.map(matchCandidate), candidates: value.candidates.map(matchCandidate), revision: value.revision
        )
    }

    func mixFacts(_ value: Components.Schemas.ClientMix) -> AllstarrMix {
        AllstarrMix(
            id: value.mixId, kind: value.kind, name: value.name, description: value.description,
            state: AllstarrMix.State(rawValue: value.state.rawValue) ?? .empty,
            itemCount: Int(value.itemCount), duration: Double(value.durationMs) / 1_000,
            updatedAt: value.updatedAt, coverURL: resourceURL(value.coverUrl), inApps: value.inApps, playlistId: value.playlistId,
            artworkURLs: value.artworkUrls.map { $0.compactMap(resourceURL) },
            section: value.section, source: value.source, sourcePlaylistId: value.sourcePlaylistId
        )
    }

    func mixTrack(_ value: Components.Schemas.ClientMixItem) -> PlayableTrack {
        PlayableTrack(
            id: value.itemId, title: value.title, artist: value.artist, artistId: value.artistId,
            album: value.album, albumId: value.albumId, duration: value.durationMs.map { Double($0) / 1_000 },
            // Newer servers name the right cover; older ones get the album's, else the song's own Primary image.
            artworkURL: resourceURL(value.artworkUrl)
                ?? (try? connection.url(path: ["Items", value.albumId ?? value.itemId, "Images", "Primary"], query: [
                    URLQueryItem(name: "fillWidth", value: "600"), URLQueryItem(name: "quality", value: "90"),
                ]))
        )
    }

    func appearance(_ value: Components.Schemas.ClientItemAppearance) -> AllstarrAppearance? {
        // Kinds added by newer servers have no tile yet.
        guard let kind = AllstarrAppearance.Kind(rawValue: value.kind) else { return nil }
        return AllstarrAppearance(
            kind: kind, id: value.id, title: value.title, subtitle: value.subtitle, coverURL: resourceURL(value.coverUrl),
            songCount: Int(value.matchedSongCount), playlistId: value.playlistId
        )
    }

    func similarAlbum(_ value: Components.Schemas.ClientSimilarAlbum) -> AllstarrSimilarAlbum {
        AllstarrSimilarAlbum(
            album: AlbumSummary(
                id: value.id, title: value.title, artist: value.artist, year: value.year.map(Int.init),
                artworkURL: resourceURL(value.coverUrl)
                    ?? (try? connection.url(path: ["Items", value.id, "Images", "Primary"], query: [
                        URLQueryItem(name: "fillWidth", value: "600"), URLQueryItem(name: "quality", value: "90"),
                    ])),
                songCount: value.songCount.map(Int.init)
            ),
            artistId: value.artistId, source: value.source, isExternal: value.isExternal,
            provider: value.provider.map(provider)
        )
    }

    func releaseArtist(_ value: Components.Schemas.ClientReleaseArtist) -> AllstarrReleaseArtist {
        AllstarrReleaseArtist(artistId: value.artistId, name: value.name, imageURL: releaseArtistImageURL(value.imageUrl))
    }

    private func releaseArtistImageURL(_ path: String?) -> URL? {
        connection.allstarrArtistImageURL(path)
    }

    func releaseFacts(_ value: Components.Schemas.ClientRelease) -> AllstarrRelease {
        AllstarrRelease(
            id: value.releaseId, title: value.title, kind: value.kind, date: value.releaseDate,
            artist: releaseArtist(value.artist), albumId: value.albumId, coverURL: resourceURL(value.coverUrl)
        )
    }

    func searchHit(_ value: Components.Schemas.LyricsSearchResult) -> LyricSearchHit {
        LyricSearchHit(
            itemId: value.itemId, title: value.title, artist: value.artist, album: value.album, albumId: value.albumId,
            isExternal: value.isExternal, text: value.line.text, startMs: value.line.startMs, endMs: value.line.endMs,
            before: value.line.before, after: value.line.after, synced: value.line.synced,
            highlights: value.highlights.compactMap {
                let start = Int($0.start)
                let length = Int($0.length)
                guard start >= 0, length >= 0, start <= value.line.text.utf16.count,
                      length <= value.line.text.utf16.count - start else { return nil }
                return NSRange(location: start, length: length)
            },
            score: value.score, source: .init(id: value.source.id, name: value.source.name)
        )
    }
}

extension JellyfinConnection {
    /// An allstarr resource path (a cover or a service icon) on this server, or nil for anything off it.
    /// An artist's picture as a release answer names it: the library's own image by item id and tag, or one of
    /// Allstarr's resources.
    func allstarrArtistImageURL(_ path: String?) -> URL? {
        guard let path, path.hasPrefix("/Items/") else {
            let url = allstarrResourceURL(path)
            if let url { CoverVersions.shared.note(url) }
            return url
        }
        guard let components = URLComponents(string: path) else { return nil }
        let parts = components.path.split(separator: "/")
        guard parts.count == 4, parts[0] == "Items", parts[2] == "Images", parts[3] == "Primary" else { return nil }
        let tag = components.queryItems?.first { $0.name == "tag" }?.value
        return musicLibrary.artworkURL(itemId: String(parts[1]), tag: tag)
    }

    func allstarrResourceURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        // Server paths are relative to the listener's mount, including behind a reverse proxy.
        let base = baseURL.appendingPathComponent("", isDirectory: true)
        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard let url = URL(string: relative, relativeTo: base)?.absoluteURL,
              url.scheme == base.scheme, url.host == base.host, url.port == base.port,
              url.user == nil, url.password == nil,
              (try? securityPolicy.validate(url)) != nil else { return nil }
        return url
    }
}
