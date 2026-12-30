import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The album a page is about, as the comparison's top card shows it.
struct AlbumMatchSubject: Equatable {
    let album: AlbumSummary
    /// One of the library's; otherwise the album is a service's and the others are the library's.
    let isLibrary: Bool
    /// "Your library", or the service's name.
    let place: String
}

/// Another album of the same title and artist, with the two ids an answer names.
struct AlbumMatchEntry: Identifiable, Equatable {
    let album: AllstarrAlbumTwins.Twin
    let libraryAlbumID: String
    let serviceAlbumID: String
    var id: String { album.id }

    init(_ album: AllstarrAlbumTwins.Twin, subject: AlbumMatchSubject) {
        self.album = album
        libraryAlbumID = subject.isLibrary ? subject.album.id : album.pageID ?? album.id
        serviceAlbumID = subject.isLibrary ? album.id : subject.album.id
    }

    var place: String { album.provider?.name ?? String(localized: "Your library") }

    /// "2019 · 12 songs"
    var counts: String { AlbumFormatting.yearAndSongs(summary(artist: "")) }

    func summary(artist: String) -> AlbumSummary {
        AlbumSummary(
            id: album.pageID ?? album.id, title: album.title, artist: artist, year: album.year,
            artworkURL: album.artworkURL, songCount: album.songCount)
    }

    /// What only one of the two has, one line each: usually the very reason the songs didn't settle it.
    var differences: [String] {
        func songs(_ list: [AllstarrAlbumTwins.Difference]) -> String {
            list.map { song in
                let title = MediaTitleFormatting.song(song.title)
                guard let length = song.durationMs, length > 0 else { return title }
                return "\(title) (\(AlbumFormatting.trackDuration(TimeInterval(length) / 1_000)))"
            }.joined(separator: ", ")
        }
        var lines: [String] = []
        if !album.onlyHere.isEmpty {
            lines.append(String(localized: "Only in your library: \(songs(album.onlyHere))"))
        }
        if !album.onlyThere.isEmpty { lines.append(String(localized: "Only on \(place): \(songs(album.onlyThere))")) }
        return lines
    }
}

/// What a library album is to the services' albums of its name: the ones to decide about, the ones its songs settled
/// and the ones a person did.
struct AlbumMatches: Equatable {
    var entries: [AlbumMatchEntry] = []
    var proven: [AlbumMatchEntry] = []
    var answers: [Answer] = []

    struct Answer: Identifiable, Equatable {
        let entry: AlbumMatchEntry
        let isSame: Bool
        var id: String { entry.id }
    }

    var isEmpty: Bool { entries.isEmpty && proven.isEmpty && answers.isEmpty }

    init() {}

    /// "Not the same" comes first among the answers: those albums are seen nowhere else.
    init(_ links: AllstarrAlbumLinks, subject: AlbumMatchSubject) {
        entries = links.candidates.map { AlbumMatchEntry($0, subject: subject) }
        proven = links.links.filter { $0.basis != .fix }.map { AlbumMatchEntry($0, subject: subject) }
        answers =
            links.notSame.map { Answer(entry: AlbumMatchEntry($0, subject: subject), isSame: false) }
            + links.links.filter { $0.basis == .fix }.map {
                Answer(entry: AlbumMatchEntry($0, subject: subject), isSame: true)
            }
    }
}

/// What an album page gives its comparison with others of the name.
struct AlbumMatching {
    let subject: AlbumMatchSubject
    /// The albums the page's own read offers to decide about.
    let offered: [AllstarrAlbumTwins.Twin]
    /// An answer was saved, so the album's sources and songs have changed.
    let changed: @MainActor () async -> Void
    /// The sheet has gone: whether anything was changed, and the album to open now.
    let closed: @MainActor (_ changed: Bool, _ opens: AlbumSummary?) -> Void
}

/// Over an album's songs: one line where nothing proves or rules out another album of its name, as an artist's page has
/// it, and the sheet that settles it. The album's source menu opens the sheet as well, to change what is settled.
struct AlbumMatchSection: View {
    let matching: AlbumMatching
    @Binding var isReviewing: Bool
    @Environment(AccountManager.self) private var accounts: AccountManager?
    /// The services' marks load through it; passed into the sheet by hand.
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// What the server said when the sheet opened or an answer was saved, nil until then.
    @State private var matches: AlbumMatches?
    /// Answered here, before the page's own read knows it.
    @State private var settled: Set<String> = []
    @State private var isLoading = false
    @State private var loadFailed = false
    @State private var isChanging = false
    /// Grows with every answer, so what the server said before one doesn't bring the answered album back.
    @State private var answersSent = 0
    @State private var hasChanged = false
    /// The album to open once the sheet has gone.
    @State private var opensAfterReview: AlbumSummary?

    private var subject: AlbumMatchSubject { matching.subject }
    private var offered: [AlbumMatchEntry] {
        matching.offered.map { AlbumMatchEntry($0, subject: subject) }.filter { !settled.contains($0.id) }
    }

    private var service: AllstarrService? {
        guard let accounts, let connection = accounts.currentConnection, connection.isAllstarr else { return nil }
        return AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
    }

    var body: some View {
        let shown = offered
        let known = matches ?? AlbumMatches()
        VStack(alignment: .leading, spacing: 0) {
            if !shown.isEmpty {
                AlbumMatchLine(entries: shown, isLibrary: subject.isLibrary) { isReviewing = true }
                    .transition(.opacity)
            }
        }
        .padding(.top, shown.isEmpty ? 0 : 14)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: shown)
        .onChange(of: subject.album.id) {
            matches = nil
            settled = []
        }
        .task(id: isReviewing) { if isReviewing { await load() } }
        .sheet(isPresented: $isReviewing, onDismiss: close) {
            AlbumMatchSheet(
                subject: subject, entries: matches?.entries ?? shown, proven: known.proven, answers: known.answers,
                isChanging: isChanging, isLoading: isLoading, loadFailed: loadFailed,
                answer: { picked, same in await send(picked, same ? .same : .notSame, closesWhenDone: true) },
                refuse: { entry in await send([entry], .notSame) },
                undo: { entry in await send([entry], .undo) },
                open: { entry in
                    opensAfterReview = entry.summary(artist: subject.album.artist)
                    isReviewing = false
                }
            )
            .environment(factsStore)
        }
    }

    /// The server tells what is settled only for a library album. Its first read of one asks the services behind the
    /// answer, so an empty one is asked for once more.
    private func load() async {
        guard subject.isLibrary, let service else { return }
        isLoading = true
        loadFailed = false
        defer { isLoading = false }
        for attempt in 0..<2 {
            if attempt > 0 {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
            let answer: AllstarrAlbumLinks?
            let sent = answersSent
            do {
                answer = try await service.albumLinks(libraryAlbumID: subject.album.id)
                loadFailed = false
            } catch {
                loadFailed = !Task.isCancelled
                continue
            }
            guard let links = answer, !Task.isCancelled, !isChanging, answersSent == sent else { continue }
            let found = AlbumMatches(links, subject: subject)
            matches = found
            if !found.isEmpty { return }
        }
    }

    /// Sends one answer per album, side by side. Returns what to tell the listener when any failed, or nil.
    private func send(
        _ entries: [AlbumMatchEntry], _ change: MatchChange, closesWhenDone: Bool = false
    ) async -> String? {
        guard !entries.isEmpty, !isChanging else { return nil }
        guard let service else { return String(localized: "Check your connection and try again.") }
        isChanging = true
        answersSent += 1
        defer {
            answersSent += 1
            isChanging = false
        }
        let subject = subject
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let results = await MatchAnswerResult.collect(Array(byID.keys)) { id in
            guard let entry = byID[id] else { return }
            let links =
                change == .undo
                ? try await service.clearAlbumLink(
                    libraryAlbumID: entry.libraryAlbumID, serviceAlbumID: entry.serviceAlbumID)
                : try await service.setAlbumLink(
                    libraryAlbumID: entry.libraryAlbumID, serviceAlbumID: entry.serviceAlbumID, same: change == .same)
            // The server no longer knows one of the two, so nothing was saved.
            guard links != nil else { throw AllstarrServiceError.notFound }
        }
        let saved = entries.filter { results[$0.id] == .saved }
        guard self.subject == subject, !saved.isEmpty else { return MatchAnswerResult.message(for: results.values) }
        hasChanged = true
        if change == .undo { settled.subtract(saved.map(\.id)) } else { settled.formUnion(saved.map(\.id)) }
        if subject.isLibrary, let links = try? await service.albumLinks(libraryAlbumID: subject.album.id) {
            matches = AlbumMatches(links, subject: subject)
        } else {
            // What was just answered isn't offered again, also when the new list can't be read now.
            let answered = Set(saved.map(\.id))
            matches?.entries.removeAll { answered.contains($0.id) }
        }
        Task { await matching.changed() }
        if change == .same, !subject.isLibrary, let first = saved.first {
            // Told they are one album, the library's page is the whole of it.
            opensAfterReview = first.summary(artist: subject.album.artist)
            isReviewing = false
        } else if closesWhenDone, (matches?.entries ?? offered).isEmpty {
            isReviewing = false
        }
        return MatchAnswerResult.message(for: results.values)
    }

    private func close() {
        let opens = opensAfterReview
        let changed = hasChanged
        opensAfterReview = nil
        hasChanged = false
        guard changed || opens != nil else { return }
        matching.closed(changed, opens)
    }
}

/// One line over the songs: the other albums' covers, where they are, and Review.
private struct AlbumMatchLine: View {
    let entries: [AlbumMatchEntry]
    let isLibrary: Bool
    let review: @MainActor () -> Void

    private var title: String {
        guard entries.count == 1 else { return String(localized: "\(entries.count) possible matches") }
        return isLibrary
            ? String(localized: "Could be the same album") : String(localized: "This may be an album in your library")
    }

    /// Where the others are; the title already says it of the library's, so that one gets its year and songs.
    private var places: String {
        if !isLibrary, entries.count == 1, let counts = entries.first?.counts, !counts.isEmpty { return counts }
        var seen: Set<String> = []
        return entries.map(\.place).filter { seen.insert($0).inserted }.formatted(.list(type: .and, width: .narrow))
    }

    var body: some View {
        MatchLine(
            artworkURLs: entries.map(\.album.artworkURL), placeholder: .album, title: title, places: places,
            hint: String(localized: "Opens a sheet to say which are the same album"), review: review)
    }
}
