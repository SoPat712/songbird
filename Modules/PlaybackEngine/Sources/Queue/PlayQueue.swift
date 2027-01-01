import Foundation
import SongbirdModels

/// One occurrence of a song in the queue, independent of other occurrences of that song.
public struct QueueEntry: Identifiable, Hashable, Codable, Sendable {
    /// The identity of this occurrence.
    public let id: UUID
    /// The song to play.
    public let track: PlayableTrack
    /// How this occurrence entered the queue.
    public let origin: Origin

    /// Creates an entry with a fresh identity unless one is supplied for restoration.
    public init(id: UUID = UUID(), track: PlayableTrack, origin: Origin) {
        self.id = id
        self.track = track
        self.origin = origin
    }

    /// How an occurrence entered the queue, independent of later moves.
    public enum Origin: String, Hashable, Codable, Sendable {
        /// A song from the album, playlist, or other starting context.
        case context
        /// A song explicitly queued by the listener.
        case user
        /// A similar song supplied by Autoplay.
        case autoplay
    }
}

/// The album, playlist, or other collection from which playback started.
public struct QueueContext: Hashable, Codable, Sendable {
    /// The type of collection.
    public let kind: Kind
    /// The server's collection identity, when available.
    public let id: String?
    /// The display title used in “from <title>”.
    public let title: String

    /// Creates the display context for a queue.
    public init(kind: Kind, id: String? = nil, title: String) {
        self.kind = kind
        self.id = id
        self.title = title
    }

    /// The supported starting collections.
    public enum Kind: String, Hashable, Codable, Sendable {
        /// An album.
        case album
        /// A playlist.
        case playlist
        /// An artist's songs.
        case artist
        /// A generated mix.
        case mix
        /// The song library.
        case songs
        /// Search results.
        case search
    }
}

/// Whether playback stops, repeats the context, or repeats the current song.
public enum RepeatMode: String, Codable, Sendable {
    /// Stop after the upcoming sections finish.
    case off
    /// Restart the original context after the upcoming sections finish.
    case all
    /// Repeat the current song on automatic ends, while allowing user skips.
    case one
}

/// A restorable playback queue with separate listener, context, and Autoplay sections.
public struct PlayQueue: Codable, Sendable, Equatable {
    /// Earlier entries, oldest first, retaining at most 200 occurrences.
    public private(set) var history: [QueueEntry] = []
    /// The entry currently playing, if any.
    public private(set) var current: QueueEntry?
    /// Songs explicitly queued by the listener, played before the remaining context.
    public private(set) var playingNext: [QueueEntry] = []
    /// The remaining songs from the starting context, including any manual moves here.
    public private(set) var continuePlaying: [QueueEntry] = []
    /// Songs played after the listener and context sections, including manual moves here.
    public private(set) var autoplay: [QueueEntry] = []
    /// The collection displayed beneath Continue Playing.
    public private(set) var context: QueueContext?
    /// Whether the remaining context is shuffled.
    public private(set) var isShuffled = false
    /// The current repeat setting.
    public private(set) var repeatMode: RepeatMode = .off
    /// Whether similar songs may be appended and played.
    public private(set) var isAutoplayOn = true

    private var originalContext: [QueueEntry] = []
    /// The last earlier entry when this context started, if there was one. Going back past the songs played since
    /// then goes through the context's own earlier songs first.
    private var lastBeforeContext: UUID?
    /// The context's songs that turning Shuffle off left out, being before the current one in the album's order. They
    /// come back when it is turned on again. Nil until Shuffle is turned off in this context.
    private var leftOutByOrder: Set<UUID>?
    /// The listener's latest destination for a moved occurrence, retained through history and restoration.
    private var explicitDestinations: [UUID: Section]?
    // Retain the next cycle's permutation so preloading and advancing choose the same song.
    private var restartIndices = QueueSequence<Int>()
    private var restartOrder: [Int] {
        get { restartIndices.elements }
        set { restartIndices = QueueSequence(newValue) }
    }

    private enum CodingKeys: String, CodingKey {
        case history, current, playingNext, continuePlaying, autoplay, context, isShuffled, repeatMode, isAutoplayOn,
            originalContext
        case explicitDestinations, lastBeforeContext, leftOutByOrder
        case restartIndices = "restartOrder"
    }

    /// The sections between which the listener can move upcoming entries.
    public enum Section: String, Hashable, Codable, Sendable {
        /// The listener's Playing Next section.
        case playingNext
        /// The remaining context's Continue Playing section.
        case continuePlaying
        /// The Autoplay section after the remaining context.
        case autoplay
    }

    /// An adjacent change between the current occurrence and an upcoming section.
    public enum Transition: Equatable, Sendable {
        /// The first upcoming occurrence became current, leaving its section.
        case forward(entryID: UUID, section: Section)
        /// The departing current occurrence returned to the front of its section.
        case backward(entryID: UUID, section: Section)
    }

    /// Creates an empty queue with Autoplay enabled and repeat disabled.
    public init() {}

    /// Identifies the occurrence that can move between the current song and the upcoming sections.
    /// Unchanged occurrences, nonadjacent jumps, and the end of the queue have no such transition.
    public func transition(to next: PlayQueue) -> Transition? {
        guard let nextID = next.current?.id, current?.id != nextID else { return nil }
        for (section, entries) in [
            (Section.playingNext, playingNext), (.continuePlaying, continuePlaying), (.autoplay, autoplay),
        ] {
            if let first = entries.first {
                if first.id == nextID { return .forward(entryID: first.id, section: section) }
                break
            }
        }
        guard previousEntry?.id == nextID, let current else { return nil }
        for (section, entries) in [
            (Section.playingNext, next.playingNext), (.continuePlaying, next.continuePlaying),
            (.autoplay, next.autoplay),
        ] {
            if entries.first?.id == current.id { return .backward(entryID: current.id, section: section) }
        }
        return nil
    }

    /// The total number of entries in all upcoming sections.
    public var upcomingCount: Int {
        playingNext.count + continuePlaying.count + autoplay.count
    }

    /// The song that comes next, whether by itself or, with Repeat One, when the listener skips: Playing Next, then the
    /// rest of what's playing, then Autoplay.
    public var nextEntry: QueueEntry? {
        playingNext.first ?? continuePlaying.first ?? (isAutoplayOn ? autoplay.first : nil)
    }

    /// The number of retained earlier songs.
    public var earlierCount: Int { history.count }

    /// How many songs the listener asked for: the album's, playlist's or other list's, and the ones queued by hand since
    /// it started, played or not. What Autoplay found isn't among them.
    public var chosenCount: Int {
        let start = history.lastIndex { $0.id == lastBeforeContext }.map { $0 + 1 } ?? 0
        let queued = [history[start...], playingNext[...], continuePlaying[...], autoplay[...]].joined()
            .count { $0.origin == .user }
        return originalContext.count + queued + (current?.origin == .user ? 1 : 0)
    }

    /// Whether the app should fetch more similar songs for Autoplay.
    public var needsAutoplay: Bool {
        isAutoplayOn && repeatMode == .off && upcomingCount < 3
    }

    /// Starts a context, preserving Playing Next and archiving the current entry.
    /// An invalid explicit index leaves the queue unchanged; an empty context clears playback.
    public mutating func start(
        _ tracks: [PlayableTrack],
        at index: Int? = nil,
        context: QueueContext? = nil,
        shuffle: Bool = false
    ) {
        var generator = SystemRandomNumberGenerator()
        start(tracks, at: index, context: context, shuffle: shuffle, using: &generator)
    }

    /// Starts a context using the supplied generator for song selection and shuffle.
    public mutating func start(
        _ tracks: [PlayableTrack],
        at index: Int? = nil,
        context: QueueContext? = nil,
        shuffle: Bool = false,
        using generator: inout some RandomNumberGenerator
    ) {
        if let index, !tracks.indices.contains(index) { return }
        archiveCurrent()
        lastBeforeContext = history.last?.id
        leftOutByOrder = nil
        self.context = context
        isShuffled = shuffle
        originalContext = tracks.map { QueueEntry(track: $0, origin: .context) }
        discardDestinations(for: autoplay)
        discardDestinations(for: continuePlaying)
        autoplay.removeAll()
        current = nil
        continuePlaying.removeAll()

        let startIndex = index ?? (shuffle ? tracks.indices.randomElement(using: &generator) : tracks.indices.first)
        if let startIndex {
            current = originalContext[startIndex]
            if shuffle {
                continuePlaying = originalContext.enumerated().compactMap { offset, entry in
                    offset == startIndex ? nil : entry
                }
                shuffleContinuePlaying(using: &generator)
            } else {
                continuePlaying = Array(originalContext.dropFirst(startIndex + 1))
            }
        }
        prepareRestart(using: &generator)
    }

    /// Inserts songs at the front of Playing Next, preserving their supplied order.
    /// When idle, the first inserted song starts immediately.
    public mutating func playNext(_ tracks: [PlayableTrack]) {
        guard !tracks.isEmpty else { return }
        playingNext.insert(contentsOf: tracks.map { QueueEntry(track: $0, origin: .user) }, at: 0)
        if current == nil { current = playingNext.removeFirst() }
    }

    /// Appends songs to Playing Next, preserving their supplied order.
    /// When idle, the first appended song starts immediately.
    public mutating func playLast(_ tracks: [PlayableTrack]) {
        guard !tracks.isEmpty else { return }
        var entries = tracks.map { QueueEntry(track: $0, origin: .user) }
        if current == nil { current = entries.removeFirst() }
        playingNext.append(contentsOf: entries)
    }

    /// Extends the context without changing current or history, shuffling additions into its remaining entries.
    public mutating func appendToContext(_ tracks: [PlayableTrack]) {
        var generator = SystemRandomNumberGenerator()
        appendToContext(tracks, using: &generator)
    }

    /// Extends the context using the supplied generator for shuffled insertion and repeat order.
    /// Existing upcoming entries and the next repeat cycle retain their relative order; an added song goes beside its
    /// own artist only when there's no other place nearby.
    public mutating func appendToContext(_ tracks: [PlayableTrack], using generator: inout some RandomNumberGenerator) {
        guard !tracks.isEmpty else { return }
        let entries = tracks.map { QueueEntry(track: $0, origin: .context) }
        let appendedIndices = originalContext.count..<(originalContext.count + entries.count)
        originalContext.append(contentsOf: entries)
        if isShuffled {
            insertShuffled(entries, at: Array(appendedIndices), using: &generator)
        } else {
            continuePlaying.append(contentsOf: entries)
            restartIndices.append(contentsOf: Array(appendedIndices))
        }
    }

    /// Inserts songs at their canonical context position without changing current or history.
    /// With shuffle disabled, songs before the current context position wait for a repeat cycle.
    /// An invalid index leaves the queue unchanged; inserting at the end appends.
    public mutating func insertIntoContext(_ tracks: [PlayableTrack], atContextIndex index: Int) {
        var generator = SystemRandomNumberGenerator()
        insertIntoContext(tracks, atContextIndex: index, using: &generator)
    }

    /// Inserts songs using the supplied generator for shuffled insertion and repeat order.
    /// Existing shuffled upcoming entries and the next repeat cycle retain their relative order.
    public mutating func insertIntoContext(
        _ tracks: [PlayableTrack],
        atContextIndex index: Int,
        using generator: inout some RandomNumberGenerator
    ) {
        guard (0...originalContext.count).contains(index), !tracks.isEmpty else { return }
        if index == originalContext.count {
            appendToContext(tracks, using: &generator)
            return
        }

        let entries = tracks.map { QueueEntry(track: $0, origin: .context) }
        let insertedIndices = index..<(index + entries.count)
        originalContext.insert(contentsOf: entries, at: index)
        restartOrder = restartOrder.map { $0 >= index ? $0 + entries.count : $0 }
        if isShuffled {
            insertShuffled(entries, at: Array(insertedIndices), using: &generator)
        } else {
            continuePlaying.append(contentsOf: entries)
            leaveOutEarlierSongs(remembering: leftOutByOrder != nil)
            restartOrder.insert(contentsOf: insertedIndices, at: index)
        }
    }

    /// Advances after an automatic end or a user skip, returning the new song.
    @discardableResult
    public mutating func advance(userInitiated: Bool = false) -> PlayableTrack? {
        var generator = SystemRandomNumberGenerator()
        return advance(userInitiated: userInitiated, using: &generator)
    }

    /// Advances using the supplied generator to plan subsequent shuffled repeat cycles.
    @discardableResult
    public mutating func advance(
        userInitiated: Bool = false,
        using generator: inout some RandomNumberGenerator
    ) -> PlayableTrack? {
        if repeatMode == .one, !userInitiated, let current { return current.track }
        archiveCurrent()
        current = nil

        if !playingNext.isEmpty {
            current = playingNext.removeFirst()
        } else if !continuePlaying.isEmpty {
            current = continuePlaying.removeFirst()
        } else if !autoplay.isEmpty {
            current = autoplay.removeFirst()
        } else if repeatMode == .all, !originalContext.isEmpty {
            // A new cycle needs new occurrence identities, including for duplicate songs.
            originalContext = originalContext.map { QueueEntry(track: $0.track, origin: .context) }
            leftOutByOrder = nil
            continuePlaying = restartOrder.map { originalContext[$0] }
            current = continuePlaying.removeFirst()
            prepareRestart(using: &generator)
        }
        return current?.track
    }

    /// Returns the next automatic song without changing the queue or consuming randomness.
    public func peekNext() -> PlayableTrack? {
        if repeatMode == .one, let current { return current.track }
        if let next = playingNext.first ?? continuePlaying.first ?? autoplay.first { return next.track }
        if repeatMode == .all, let index = restartIndices.first { return originalContext[index].track }
        return nil
    }

    /// The next `count` automatic songs in the order they'd play, without changing the queue or consuming randomness.
    /// None with repeat-one, where the playing song plays again; with repeat-all the next cycle's first songs follow
    /// the last.
    public func peekUpcoming(_ count: Int) -> [PlayableTrack] {
        guard count > 0, repeatMode != .one else { return [] }
        var tracks = Array([playingNext, continuePlaying, autoplay].joined().prefix(count).map(\.track))
        if tracks.count < count, repeatMode == .all {
            tracks += restartIndices.prefix(count - tracks.count).map { originalContext[$0].track }
        }
        return tracks
    }

    /// What `previous()` goes to: the song played last. For the song a context started at, that is the song before it
    /// in the context, so an album started at its fifth song goes back to the fourth.
    public var previousEntry: QueueEntry? { earlierInContext ?? history.last }

    private var earlierInContext: QueueEntry? {
        guard !isShuffled, history.last?.id == lastBeforeContext, let current,
            let index = originalContext.firstIndex(where: { $0.id == current.id }), index > 0
        else { return nil }
        let earlier = originalContext[index - 1]
        let isUpcoming = [playingNext, continuePlaying, autoplay].joined().contains { $0.id == earlier.id }
        return isUpcoming ? nil : earlier
    }

    /// Goes back to `previousEntry` and returns current to its latest chosen section or source.
    @discardableResult
    public mutating func previous() -> PlayableTrack? {
        guard let previous = earlierInContext ?? history.popLast() else { return nil }
        if let current { restoreUpcoming([current]) }
        current = previous
        leftOutByOrder?.remove(previous.id)
        return previous.track
    }

    /// Plays an upcoming or retained earlier occurrence, preserving the skipped entries in order.
    public mutating func jump(to entryID: UUID) {
        if let index = history.firstIndex(where: { $0.id == entryID }) {
            let target = history[index]
            var restored = Array(history.dropFirst(index + 1))
            if let current { restored.append(current) }
            history.removeSubrange(index...)
            restoreUpcoming(restored)
            current = target
        } else if let target = Self.takeEntry(entryID, from: &playingNext) {
            archiveCurrent()
            appendHistory(target.skipped)
            current = target.entry
        } else if let target = Self.takeEntry(entryID, from: &continuePlaying) {
            archiveCurrent()
            appendHistory(playingNext + target.skipped)
            playingNext.removeAll()
            current = target.entry
        } else if let target = Self.takeEntry(entryID, from: &autoplay) {
            archiveCurrent()
            appendHistory(playingNext + continuePlaying + target.skipped)
            playingNext.removeAll()
            continuePlaying.removeAll()
            current = target.entry
        }
    }

    /// Removes matching upcoming occurrences, leaving current and history untouched.
    public mutating func remove(_ entryIDs: Set<UUID>) {
        discardDestinations(for: (playingNext + continuePlaying + autoplay).filter { entryIDs.contains($0.id) })
        playingNext.removeAll { entryIDs.contains($0.id) }
        continuePlaying.removeAll { entryIDs.contains($0.id) }
        autoplay.removeAll { entryIDs.contains($0.id) }
    }

    /// Moves an entry within or between upcoming sections, keeping its identity and origin.
    /// The destination index is clamped to the section's bounds after removal.
    public mutating func move(_ entryID: UUID, to section: Section, at index: Int) {
        let entry: QueueEntry
        if let source = playingNext.firstIndex(where: { $0.id == entryID }) {
            entry = playingNext.remove(at: source)
        } else if let source = continuePlaying.firstIndex(where: { $0.id == entryID }) {
            entry = continuePlaying.remove(at: source)
        } else if let source = autoplay.firstIndex(where: { $0.id == entryID }) {
            entry = autoplay.remove(at: source)
        } else {
            return
        }
        if explicitDestinations == nil { explicitDestinations = [:] }
        explicitDestinations?[entryID] = section
        switch section {
        case .playingNext:
            playingNext.insert(entry, at: min(max(index, 0), playingNext.count))
        case .continuePlaying:
            continuePlaying.insert(entry, at: min(max(index, 0), continuePlaying.count))
        case .autoplay:
            autoplay.insert(entry, at: min(max(index, 0), autoplay.count))
        }
    }

    /// Removes all upcoming songs in Playing Next.
    public mutating func clearPlayingNext() {
        discardDestinations(for: playingNext)
        playingNext.removeAll()
    }

    /// Removes all upcoming songs in Continue Playing. They leave the context as well, so neither Shuffle nor Repeat
    /// brings them back; the songs of it that have played, and those moved to other sections, stay.
    public mutating func clearContinuePlaying() {
        let cleared = Set(continuePlaying.map(\.id))
        guard !cleared.isEmpty else { return }
        discardDestinations(for: continuePlaying)
        continuePlaying.removeAll()
        if leftOutByOrder != nil { leftOutByOrder = [] }
        // The next cycle keeps the order it was planned in.
        var places: [Int: Int] = [:]
        for (index, entry) in originalContext.enumerated() where !cleared.contains(entry.id) {
            places[index] = places.count
        }
        restartOrder = restartOrder.compactMap { places[$0] }
        originalContext.removeAll { cleared.contains($0.id) }
    }

    /// The songs of the starting context, in its own order.
    public var contextTracks: [PlayableTrack] { originalContext.map(\.track) }

    /// Removes the songs Autoplay picked from its section. Songs the listener moved there stay.
    public mutating func clearAutoplay() {
        let picked = autoplay.filter { $0.origin == .autoplay }
        discardDestinations(for: picked)
        autoplay.removeAll { $0.origin == .autoplay }
    }

    /// Changes shuffle for Continue Playing while keeping the current song and other sections.
    public mutating func setShuffle(_ on: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffle(on, using: &generator)
    }

    /// Changes shuffle using the supplied generator, restoring remaining context order when disabled. That leaves out
    /// the songs before the current one; enabled again, shuffle takes them back with the rest.
    public mutating func setShuffle(_ on: Bool, using generator: inout some RandomNumberGenerator) {
        guard on != isShuffled else { return }
        isShuffled = on
        if on {
            if let leftOut = leftOutByOrder, !leftOut.isEmpty {
                continuePlaying += originalContext.filter { leftOut.contains($0.id) }
            }
            leftOutByOrder = nil
            shuffleContinuePlaying(using: &generator)
        } else {
            leaveOutEarlierSongs(remembering: true)
        }
        prepareRestart(using: &generator)
    }

    /// Changes the repeat behavior without moving any entries.
    public mutating func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
    }

    /// Enables or disables Autoplay. Its upcoming picks go when it is disabled; songs the listener moved into its
    /// section move to the end of Continue Playing.
    public mutating func setAutoplay(_ on: Bool) {
        guard on != isAutoplayOn else { return }
        isAutoplayOn = on
        if !on {
            // A new activation requests fresh recommendations instead of restoring a saved list.
            clearAutoplay()
            for entry in autoplay { explicitDestinations?[entry.id] = .continuePlaying }
            continuePlaying.append(contentsOf: autoplay)
            autoplay.removeAll()
        }
    }

    /// Points queued songs at their library copies once allstarr has added them, keeping every entry's place
    /// and identity. The song playing now keeps what it started with, and history stays as it was heard.
    public mutating func replaceTrackIDs(_ libraryIDs: [String: String]) {
        guard !libraryIDs.isEmpty else { return }
        func replace(in entries: inout [QueueEntry]) {
            for index in entries.indices {
                guard let libraryID = libraryIDs[entries[index].track.id] else { continue }
                var track = entries[index].track
                track.id = libraryID
                entries[index] = QueueEntry(id: entries[index].id, track: track, origin: entries[index].origin)
            }
        }
        replace(in: &playingNext)
        replace(in: &continuePlaying)
        replace(in: &autoplay)
        replace(in: &originalContext)
    }

    /// Gives every occurrence, the playing one and those played included, the cover address `newest` returns for
    /// its song, after a cover changed on the server (`CoverVersions`).
    public mutating func replaceArtwork(_ newest: (PlayableTrack) -> URL?) {
        replaceEverywhere { track in
            var track = track
            track.artworkURL = newest(track)
            return track
        }
    }

    /// Gives every occurrence of a song, the playing one and those played included, all of its artists.
    public mutating func credit(_ artists: [TrackArtist], to songID: String) {
        replaceEverywhere { $0.id == songID ? $0.crediting(artists) : $0 }
    }

    private mutating func replaceEverywhere(_ change: (PlayableTrack) -> PlayableTrack) {
        func replaced(_ entry: QueueEntry) -> QueueEntry {
            let track = change(entry.track)
            guard track != entry.track else { return entry }
            return QueueEntry(id: entry.id, track: track, origin: entry.origin)
        }
        func replace(in entries: inout [QueueEntry]) {
            for index in entries.indices { entries[index] = replaced(entries[index]) }
        }
        replace(in: &history)
        current = current.map(replaced)
        replace(in: &playingNext)
        replace(in: &continuePlaying)
        replace(in: &autoplay)
        replace(in: &originalContext)
    }

    /// Appends similar songs while enabled, excluding song IDs already playing or in any upcoming section.
    public mutating func appendAutoplay(_ tracks: [PlayableTrack]) {
        guard isAutoplayOn else { return }
        var upcomingIDs = Set((playingNext + continuePlaying + autoplay).map { $0.track.id })
        if let current { upcomingIDs.insert(current.track.id) }
        for track in tracks where upcomingIDs.insert(track.id).inserted {
            autoplay.append(QueueEntry(track: track, origin: .autoplay))
        }
    }

    private mutating func archiveCurrent() {
        if let current { appendHistory([current]) }
    }

    private mutating func appendHistory(_ entries: [QueueEntry]) {
        history.append(contentsOf: entries)
        if history.count > 200 {
            let excess = history.count - 200
            discardDestinations(for: history.prefix(excess))
            history.removeFirst(excess)
        }
    }

    private mutating func restoreUpcoming(_ entries: [QueueEntry]) {
        let listener = entries.filter { destination(for: $0) == .playingNext }
        let context = entries.filter { destination(for: $0) == .continuePlaying }
        let similar = entries.filter { destination(for: $0) == .autoplay }
        playingNext.insert(contentsOf: listener, at: 0)
        continuePlaying.insert(contentsOf: context, at: 0)
        autoplay.insert(contentsOf: similar, at: 0)
    }

    private func destination(for entry: QueueEntry) -> Section {
        let section =
            explicitDestinations?[entry.id]
            ?? {
                switch entry.origin {
                case .user: .playingNext
                case .context: .continuePlaying
                case .autoplay: .autoplay
                }
            }()
        // With Autoplay off its section isn't shown, and a song that came back to it would play unseen.
        return section == .autoplay && !isAutoplayOn ? .continuePlaying : section
    }

    private mutating func discardDestinations(for entries: some Sequence<QueueEntry>) {
        guard var destinations = explicitDestinations else { return }
        for entry in entries { destinations.removeValue(forKey: entry.id) }
        explicitDestinations = destinations.isEmpty ? nil : destinations
    }

    private static func takeEntry(
        _ entryID: UUID,
        from entries: inout [QueueEntry]
    ) -> (entry: QueueEntry, skipped: [QueueEntry])? {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return nil }
        let result = (entries[index], Array(entries.prefix(index)))
        entries.removeSubrange(...index)
        return result
    }

    /// The song that plays before Continue Playing.
    private var beforeContinuePlaying: PlayableTrack? { (playingNext.last ?? current)?.track }

    private mutating func shuffleContinuePlaying(using generator: inout some RandomNumberGenerator) {
        let order = BalancedShuffle.order(
            of: continuePlaying.map(\.track), after: beforeContinuePlaying, using: &generator)
        continuePlaying = order.map { continuePlaying[$0] }
    }

    private mutating func prepareRestart(using generator: inout some RandomNumberGenerator) {
        restartOrder =
            isShuffled
            ? BalancedShuffle.round(
                of: originalContext.map(\.track), after: continuePlaying.last?.track ?? beforeContinuePlaying,
                using: &generator)
            : Array(originalContext.indices)
    }

    /// Adds the context's new `entries`, found there at `indices`, to what's left of this round and to the next one.
    private mutating func insertShuffled(
        _ entries: [QueueEntry], at indices: [Int], using generator: inout some RandomNumberGenerator
    ) {
        let existing = continuePlaying
        let before = beforeContinuePlaying?.shuffleArtist
        let nextRound = restartIndices.first.flatMap { originalContext[$0].track.shuffleArtist }
        let places = BalancedShuffle.places(
            for: entries, among: existing.count, artistOf: \.track.shuffleArtist,
            artistAt: { index in
                if index < 0 { return before }
                return index < existing.count ? existing[index].track.shuffleArtist : nextRound
            }, using: &generator)
        continuePlaying = []
        continuePlaying.reserveCapacity(existing.count + entries.count)
        var taken = 0
        for (place, entry) in places {
            continuePlaying.append(contentsOf: existing[taken..<place])
            continuePlaying.append(entry)
            taken = place
        }
        continuePlaying.append(contentsOf: existing[taken...])

        let context = originalContext
        restartIndices.insertShuffled(
            indices, artistOf: { context[$0].track.shuffleArtist },
            after: continuePlaying.last?.track.shuffleArtist, using: &generator)
    }

    private mutating func leaveOutEarlierSongs(remembering: Bool) {
        let before = Set(continuePlaying.map(\.id))
        restoreContextOrder()
        guard remembering else { return }
        leftOutByOrder = (leftOutByOrder ?? []).union(before.subtracting(continuePlaying.map(\.id)))
    }

    private mutating func restoreContextOrder() {
        let previous = continuePlaying
        let positions = Dictionary(
            uniqueKeysWithValues: originalContext.enumerated().map { ($0.element.id, $0.offset) })
        let anchor =
            current.flatMap { positions[$0.id] }
            ?? history.reversed().compactMap { positions[$0.id] }.first
            ?? -1
        let remainingIDs = Set(continuePlaying.map(\.id))
        var ordered = originalContext.enumerated().compactMap { offset, entry in
            offset > anchor && remainingIDs.contains(entry.id) ? entry : nil
        }.makeIterator()
        // Preserve manually moved entries from outside the context rather than replacing the whole section.
        continuePlaying = continuePlaying.compactMap { entry in
            positions[entry.id] == nil ? entry : ordered.next()
        }
        if explicitDestinations != nil {
            let retainedIDs = Set(continuePlaying.map(\.id))
            discardDestinations(for: previous.filter { !retainedIDs.contains($0.id) })
        }
    }
}
