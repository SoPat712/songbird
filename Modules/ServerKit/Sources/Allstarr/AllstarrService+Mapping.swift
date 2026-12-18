import AllstarrAPI
import Foundation
import LyricsKit
import SongbirdModels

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
    public static func detail(
        title: String?, album: String?, duration: TimeInterval?, songDuration: TimeInterval?
    ) -> String {
        let duration = duration.flatMap { $0.isFinite && $0 >= 0 && $0 < Double(Int.max) ? $0 : nil }
        let length = duration.map { value in
            let seconds = Int(value)
            return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
        }
        if let duration, let length, let songDuration, songDuration.isFinite, songDuration >= 0,
            abs(duration - songDuration) <= 2
        {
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
        AllstarrProvider(
            id: value.id, name: value.name, iconURL: resourceURL(value.iconUrl), glyphURL: resourceURL(value.glyphUrl))
    }

    func richLyrics(_ value: Components.Schemas.RichLyrics) -> Lyrics? {
        func nonempty(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        let timing =
            Lyrics.Timing(rawValue: value.format)
            ?? (value.lines.contains { !$0.words.isEmpty }
                ? .word : (value.lines.contains { $0.startMs != nil } ? .line : .plain))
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
                    id: $0.sourceId, format: $0.format.flatMap(AllstarrLyricsFormat.init(rawValue:)),
                    preview: $0.preview,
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
                    id: $0.sourceId, format: $0.format.flatMap(AllstarrLyricsFormat.init(rawValue:)),
                    preview: $0.preview,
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
        AllstarrLyricsSources(
            sources: [], chosen: value.chosen.map(lyricsChosen), revision: lyricsRevision(value.revision))
    }

    func matchCandidate(_ value: Components.Schemas.ClientMatchCandidate) -> AllstarrMatchCandidate {
        AllstarrMatchCandidate(
            id: value.candidateId, title: value.title, artist: value.artist, album: value.album,
            duration: value.durationMs.map { Double($0) / 1_000 }, isrc: value.isrc,
            provider: provider(value.provider), isExternal: value.isExternal, confidence: value.confidence,
            reasons: value.reasons
        )
    }

    func matchFacts(_ value: Components.Schemas.ClientItemMatch) -> AllstarrMatch {
        AllstarrMatch(
            state: value.state, confidence: value.confidence, authority: value.authority,
            current: value.current.map(matchCandidate), candidates: value.candidates.map(matchCandidate),
            revision: value.revision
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
            (try? securityPolicy.validate(url)) != nil
        else { return nil }
        return url
    }
}
