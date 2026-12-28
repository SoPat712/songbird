import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The Lyrics tab's second group: songs that lyrics services found for the line, under the library's own
/// matches. It fills in a second or two after them.
struct ServiceLyricGroup {
    var hits: [ServiceLyricHit] = []
    /// The services are being asked, or will be once typing pauses.
    var isSearching = false
    /// Names of services that were asked and didn't answer.
    var unavailable: [String] = []
    var playingID: String?
    /// Plays the song; the second value is where its matched line starts, in milliseconds, to start there.
    var play: @MainActor (ServiceLyricHit, Int64?) -> Void = { _, _ in }
    /// For a hit with nothing to play: looks the song up by its title and artist.
    var find: @MainActor (ServiceLyricHit) -> Void = { _ in }

    var isShown: Bool { isSearching || !hits.isEmpty }
}

/// A group's title on the Lyrics tab, shown once there are two groups.
struct LyricSearchGroupHeader: View {
    let title: String
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        SectionHeading(title: title, size: .detail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, pageMargin)
            .padding(.top, 18)
            .padding(.bottom, 6)
    }
}

struct LyricSearchServiceSection: View {
    let group: ServiceLyricGroup
    /// False when the page draws the group's heading itself, with rows of its own under it.
    var showsHeader = true
    /// Where a hit's line starts in its song's lyrics, once looked for; nil start when it couldn't be placed.
    var line: (ServiceLyricHit) -> (start: Int64?, isResolved: Bool) = { _ in (nil, true) }
    var resolve: @MainActor (ServiceLyricHit) async -> Void = { _ in }
    /// Plays a hit, from its line when the flag is set.
    var play: @MainActor (ServiceLyricHit, Bool) -> Void = { _, _ in }
    var preparingID: String?
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader { LyricSearchGroupHeader(title: String(localized: "From your services")) }
            VStack(spacing: 0) {
                ForEach(group.hits) { hit in
                    let line = line(hit)
                    ServiceLyricRow(
                        hit: hit, lineStart: line.start, hasResolvedLine: line.isResolved,
                        play: { play(hit, $0) }, find: { group.find(hit) }
                    )
                    .disabled(group.playingID == hit.id || preparingID == hit.id)
                    .transition(.opacity)
                    .task(id: hit) { await resolve(hit) }
                }
            }
            .songRowEnd()
            .songListMargins()
            if group.isSearching {
                // Rows of the group's own shape stand in while the services answer, so nothing jumps when they do.
                ShimmerSkeleton(count: group.hits.isEmpty ? 2 : 1, showsTitle: false)
                    .padding(.horizontal, pageMargin)
                    .accessibilityLabel("Searching your services")
                    .transition(.opacity)
            } else if let note = Self.note(unavailable: group.unavailable) {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, pageMargin)
                    .padding(.top, 10)
                    .transition(.opacity)
            }
        }
    }

    /// Says which services didn't answer, so an empty or short group isn't read as "no such song".
    static func note(unavailable: [String]) -> String? {
        guard !unavailable.isEmpty else { return nil }
        let names = unavailable.formatted(.list(type: .and))
        return String(localized: "\(names) didn't answer. Try again in a moment.")
    }
}

struct ServiceLyricRow: View {
    let hit: ServiceLyricHit
    let lineStart: Int64?
    let hasResolvedLine: Bool
    let play: @MainActor (Bool) -> Void
    let find: @MainActor () -> Void
    @ScaledMetric(relativeTo: .body) private var titleSize = 16

    private var isPlayable: Bool { hit.track != nil }
    /// What the song plays is still being looked for; a tap is kept and plays it once found.
    private var isMatching: Bool { hit.isMatching && hit.track == nil }
    /// As a library match's row: a tap plays from the line once it is placed in the song's lyrics, and a button
    /// at the right plays from the start (the row was a menu, which morphed out of it).
    private var playsFromLine: Bool { isPlayable && lineStart != nil }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                isPlayable || isMatching ? play(playsFromLine) : find()
            } label: {
                rowLabel
            }
            if playsFromLine {
                Button {
                    play(false)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .reachesIntoMargin()
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(MediaTitleFormatting.song(hit.title)), \(MediaTitleFormatting.artist(hit.artist)), \(hit.text)"
        )
        .accessibilityHint(
            playsFromLine
                ? String(localized: "Plays from this line")
                : isMatching
                    ? String(localized: "Plays once the song is found")
                    : isPlayable
                        ? String(localized: "Play from the start") : String(localized: "Searches for this song")
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { isPlayable || isMatching ? play(playsFromLine) : find() }
        .accessibilityActions {
            if isPlayable, lineStart != nil || !hasResolvedLine {
                Button("From This Line") { play(true) }
                Button("From the Start") { play(false) }
            }
        }
        // Once its song is found, a service's match swipes like every song row.
        .songSwipes(
            LibraryTrack(track: hit.track ?? PlayableTrack(id: "", title: "", artist: "")), isEnabled: isPlayable,
            gutter: 18
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)
                .padding(.leading, 56)
                .accessibilityHidden(true)
        }
    }

    private var rowLabel: some View {
        HStack(spacing: 12) {
            ArtworkImage(url: hit.cover, cornerRadius: SongbirdRadius.coverRow)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(MediaTitleFormatting.song(hit.title))
                    .font(.system(size: titleSize, weight: .medium))
                    .foregroundStyle(.primary)
                Text(LyricSearchFormatting.quote(hit, font: .footnote.bold(), highlightForeground: .primary))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                HStack(spacing: 5) {
                    // A service without a mark would leave an empty slot before the artist's name.
                    if let source = hit.source, source.iconURL != nil || source.glyphURL != nil {
                        SongProviderIcon(provider: source, size: 14)
                            .accessibilityHidden(true)
                    }
                    Text(MediaTitleFormatting.artist(hit.artist))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A song nothing could be matched to isn't playable; the row looks it up instead. While the match is
            // still being looked for, the same slot turns. The button for "from the start" stands there otherwise.
            if !playsFromLine { trailingSlot }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 66)
        .contentShape(.rect)
    }

    private var trailingSlot: some View {
        ZStack(alignment: .trailing) {
            if isMatching {
                LoadingDots(size: .small, color: .secondary)
                    .transition(.opacity)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .opacity(isPlayable ? 0 : 1)
                    .transition(.opacity)
            }
        }
        // Ends where the other rows' play glyph does. The dots are wider: centered over it they ran into the scroll bar.
        .frame(width: 44, height: 44, alignment: .trailing)
        .accessibilityHidden(true)
    }
}

extension LyricSearchFormatting {
    /// A service's line in quotation marks with the matched words set off, like a library match's.
    static func quote(_ hit: ServiceLyricHit, font: Font, highlightForeground: Color) -> AttributedString {
        let prefix = "“"
        let text = prefix + hit.text + "”"
        var result = AttributedString(text)
        for highlight in hit.highlights {
            guard
                let range = Range(
                    NSRange(location: prefix.utf16.count + highlight.location, length: highlight.length), in: text
                ),
                let lower = AttributedString.Index(range.lowerBound, within: result),
                let upper = AttributedString.Index(range.upperBound, within: result)
            else { continue }
            result[lower..<upper].font = font
            result[lower..<upper].foregroundColor = highlightForeground
        }
        return result
    }
}

#Preview("Lyric search · From your services") {
    let line = "Something in the way that you walk"
    let provider = AllstarrProvider(id: "lyricline", name: "Lyric Line", iconURL: nil)
    ScrollView {
        LyricSearchServiceSection(
            group: ServiceLyricGroup(
                hits: [
                    ServiceLyricHit(
                        id: "1", title: "Harbor Lights", artist: "The Lanterns", text: line,
                        highlights: [NSRange(location: 0, length: 9)], provider: provider,
                        track: PlayableTrack(id: "harbor", title: "Harbor Lights", artist: "The Lanterns"),
                        trackIDs: ["harbor"]
                    ),
                    ServiceLyricHit(
                        id: "2", title: "Small Craft Warning", artist: "Mira Holt", text: line,
                        highlights: [], provider: provider, track: nil, trackIDs: []
                    ),
                ],
                isSearching: true, unavailable: []
            ))
    }
}

#if DEBUG
extension ServiceLyricSearch {
    /// Made-up hits for `-SongbirdDebugFakeLyricServices`: two songs to play (one from a service), one that nothing was
    /// matched to, and a service that didn't answer.
    /// The sample as the first of two answers: the same songs, with what they play still to come.
    var matching: ServiceLyricSearch {
        var copy = self
        for index in copy.hits.indices {
            copy.hits[index].track = nil
            copy.hits[index].trackIDs = []
            copy.hits[index].source = nil
            copy.hits[index].isMatching = true
        }
        return copy
    }

    static func debugSample(for query: String) -> ServiceLyricSearch {
        let lyrics = AllstarrProvider(id: "lyricline", name: "Lyric Line", iconURL: nil)
        let line = "And \(query) when the lights go low"
        let highlight = [NSRange(location: 4, length: query.utf16.count)]
        func hit(_ id: String, _ title: String, _ artist: String, playable: Bool, service: String?) -> ServiceLyricHit {
            ServiceLyricHit(
                id: id, title: title, artist: artist, text: line, highlights: highlight, provider: lyrics,
                source: service.map { AllstarrProvider(id: $0.lowercased(), name: $0, iconURL: nil) },
                track: playable ? PlayableTrack(id: "debug-\(id)", title: title, artist: artist) : nil,
                trackIDs: playable ? ["debug-\(id)"] : []
            )
        }
        return ServiceLyricSearch(
            hits: [
                hit("1", "Regatta", "Okoro & Vale", playable: true, service: "Comet"),
                hit("2", "Small Craft Warning", "Mira Holt", playable: true, service: nil),
                hit("3", "Paper Harbor", "The Lanterns", playable: false, service: nil),
            ],
            unavailable: ["QQ Music"]
        )
    }
}
#endif
