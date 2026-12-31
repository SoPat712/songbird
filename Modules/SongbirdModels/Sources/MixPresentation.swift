import Foundation

/// Display rules for mixes shared by Home and its tests.
public enum MixPresentation {
    /// Empty mixes have nothing to play; building and needs-listening mixes still show their state.
    public static func showsOnHome(_ mix: AllstarrMix) -> Bool {
        mix.state != .empty
    }

    /// "Just Dropped", the mix of new releases (the server's kind `release-radar`).
    public static func isNewReleasesMix(_ mix: AllstarrMix) -> Bool {
        mix.kind.lowercased().filter(\.isLetter) == "releaseradar"
    }

    /// Made for you as Home and For You list it: a new order each day, the same all day and on every page, so the
    /// first screen isn't the same mixes every time. Ready mixes are dealt in the day's
    /// order; locked ones follow in the server's. Where the page shows New releases, "Just Dropped" is left out:
    /// it lists the same songs.
    ///
    /// Freshest first was the first choice, but had nothing to order by: the server rebuilds every mix in one pass,
    /// so all thirteen carry the same time.
    public static func madeForYou<Item>(
        _ mixes: [Item], showsNewReleases: Bool, on day: Date = .now, calendar: Calendar = .current,
        summary: (Item) -> AllstarrMix
    ) -> [Item] {
        let listed = mixes.filter { !(showsNewReleases && isNewReleasesMix(summary($0))) }
        // The date as the listener's calendar writes it, so the order turns over at their midnight.
        let date = calendar.dateComponents([.year, .month, .day], from: day)
        let today = (date.year ?? 0) * 10_000 + (date.month ?? 0) * 100 + (date.day ?? 0)
        let ready = listed.enumerated().filter { summary($0.element).state == .ready }
            .map { (offset: $0.offset, element: $0.element, place: dailyPlace(of: summary($0.element), on: today)) }
            .sorted { $0.place != $1.place ? $0.place < $1.place : $0.offset < $1.offset }
        return ready.map(\.element) + listed.filter { summary($0).state != .ready }
    }

    /// Where a mix falls in a day's order: the same on every device and after every launch, which Swift's own
    /// hashing is not. A mix is known by its kind and name, which stay put when its id is spelled another way.
    private static func dailyPlace(of mix: AllstarrMix, on day: Int) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(day)|\(mix.kind)|\(mix.name)".utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    /// The mix's reason line, or nil when it's blank or only repeats the title (with or without "Made for you ·").
    public static func reason(_ reason: String, title: String) -> String? {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleKey = title.lowercased().filter { !$0.isWhitespace }
        var reasonKey = reason.lowercased().filter { !$0.isWhitespace }
        guard !reasonKey.isEmpty, reasonKey != titleKey else { return nil }
        let prefix = "madeforyou·"
        if reasonKey.hasPrefix(prefix) {
            reasonKey.removeFirst(prefix.count)
        }
        return reasonKey.isEmpty || reasonKey == titleKey ? nil : reason
    }

    /// The covers a mosaic draws: four different ones, or else just the first, so a mix or playlist with
    /// fewer distinct covers shows one big cover instead of repeats or empty squares.
    public static func mosaicCovers(_ urls: [URL]) -> [URL] {
        var seen: Set<URL> = []
        let distinct = urls.filter { seen.insert($0).inserted }
        return distinct.count >= 4 ? Array(distinct.prefix(4)) : Array(distinct.prefix(1))
    }

    /// One cover for each album among the songs, in their order. Navidrome gives every song an address of its own for
    /// the same picture, so by the addresses alone one album filled a whole mosaic.
    public static func albumCovers(_ tracks: some Sequence<PlayableTrack>) -> [URL] {
        var albums: Set<String> = []
        return tracks.compactMap { track in
            guard let url = track.artworkURL, albums.insert(track.albumId ?? url.absoluteString).inserted else {
                return nil
            }
            return url
        }
    }
}
