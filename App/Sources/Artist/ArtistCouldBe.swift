import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// An artist that might be the one on this page, where the server can't prove it either way: a same-named service
/// artist beside a library artist, or a library artist beside a service one (Allstarr's `candidates` and `couldBe`).
/// The listener settles it in the review sheet with Same Artist or Not the Same.
struct ArtistCouldBeEntry: Identifiable, Equatable {
    /// The id the other artist's page opens by.
    let id: String
    let name: String
    let artworkURL: URL?
    /// The service the other artist is on, by id and name; nil when the other artist is the library's.
    let sourceID: String?
    let sourceName: String?
    let reason: String?
    let facts: AllstarrArtistFacts
    /// The covers of `facts.albums`, in the same order.
    let coverURLs: [URL?]
    let libraryArtistID: String
    let serviceArtistID: String

    init(
        id: String, name: String, artworkURL: URL?, sourceID: String? = nil, sourceName: String?, reason: String?,
        facts: AllstarrArtistFacts = AllstarrArtistFacts(), coverURLs: [URL?] = [],
        libraryArtistID: String, serviceArtistID: String
    ) {
        self.id = id
        self.name = name
        self.artworkURL = artworkURL
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.reason = reason
        self.facts = facts
        self.coverURLs = coverURLs
        self.libraryArtistID = libraryArtistID
        self.serviceArtistID = serviceArtistID
    }

    /// The server hadn't heard from the service yet when it told of this artist.
    var lacksComparison: Bool { facts.albums.isEmpty || facts.sharedAlbums == nil }
}

/// Under an artist page's services:
/// - one line where nothing proves or rules out same-named artists: their pictures, where they are, and Review,
///   which opens a sheet that answers any number of them at once. A card per artist had asked one at a time and
///   left too little to judge by;
/// - one quiet line where all of them are answered, which opens the same sheet to take an answer back;
/// - on a service artist proven to be one of the listener's, a line that opens the library artist. Every place the
///   artist is goes in the services line above it, which `tied` tells the page to list.
struct ArtistCouldBeSection: View {
    let artist: ArtistSummary
    /// The page's own artist in full, for the sheet's comparison: counts, genres and covers.
    var detail: ArtistDetail? = nil
    /// The library artist a service artist is proven to be, or nil; set again on every load.
    var tied: @MainActor (String?) -> Void = { _ in }
    /// The artist's services have changed: the listener answered, or the server found more while the page was open.
    var answered: @MainActor () -> Void = {}
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    /// The services' marks load through it; passed into the sheet by hand.
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entries: [ArtistCouldBeEntry] = []
    @State private var proven: ArtistCouldBeEntry?
    /// What was answered before. On a service artist's page only the answers given since it opened, as the server
    /// doesn't tell those.
    @State private var answers: [ArtistMatchAnswer] = []
    @State private var loadedFor: Request?
    @State private var isChanging = false
    /// Grows with every answer, so what the server said before one doesn't bring the answered artist back.
    @State private var answersSent = 0
    @State private var isReviewing = false
    /// The artist to open once the sheet has gone.
    @State private var opensAfterReview: ArtistCouldBeEntry?

    private struct Request: Hashable {
        let artistID: String
        let source: LibrarySourceID
        let capabilities: AllstarrCapabilities?
        /// Only the made-up entries of test builds word themselves with the page's own name and borrow its covers,
        /// both of which can arrive late.
        var fixtureName = ""
        var fixtureCovers = 0
    }

    private var request: Request {
        var request = Request(
            artistID: artist.id,
            source: LibrarySourceID(
                accountID: accounts?.currentAccountId, musicConnection: accounts?.currentMusicConnection
            ), capabilities: accounts?.currentCapabilities)
        #if DEBUG
        if Self.usesFixture {
            request.fixtureName = artist.name
            request.fixtureCovers = detail?.albums.count ?? 0
        }
        #endif
        return request
    }

    #if DEBUG
    /// `-SongbirdDebugCouldBeFixture`: made-up same-named artists on every artist page, to draw the line and the
    /// sheet without a server that has an unproven pair.
    private static let usesFixture = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugCouldBeFixture")
    /// `-SongbirdDebugCouldBeReview`: opens the sheet as the page appears, for screenshots.
    private static let opensReview = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugCouldBeReview")
    #endif

    private var isServiceArtist: Bool { artist.id.hasPrefix("ext-") }

    private var service: AllstarrService? {
        guard let accounts, let connection = accounts.currentConnection, connection.isAllstarr else { return nil }
        return AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
    }

    var body: some View {
        let isCurrent = loadedFor == request
        let shown = isCurrent ? entries : []
        let provenLine = isCurrent ? proven : nil
        let given = isCurrent ? answers : []
        VStack(alignment: .leading, spacing: 10) {
            if let provenLine { provenRow(provenLine) }
            if !shown.isEmpty {
                ArtistMatchLine(entries: shown, isServiceArtist: isServiceArtist) { isReviewing = true }
                    .transition(.opacity)
            } else if !given.isEmpty {
                answersRow(given)
                    .transition(.opacity)
            }
        }
        .padding(.top, shown.isEmpty && provenLine == nil && given.isEmpty ? 0 : 10)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: shown)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: given)
        .task(id: request) { await load() }
        .task(id: isReviewing) { await refreshForReview() }
        .sheet(isPresented: $isReviewing, onDismiss: openAfterReview) {
            ArtistMatchSheet(
                subject: subject, entries: shown, answers: given, isServiceArtist: isServiceArtist,
                isChanging: isChanging,
                answer: { picked, same in await answer(picked, same: same) },
                undo: { given in await undo(given) },
                open: { entry in
                    opensAfterReview = entry
                    isReviewing = false
                },
                initialSelection: debugSelection(shown)
            )
            .environment(factsStore)
        }
    }

    /// Test builds opening the sheet for a screenshot pick the artists that share music, to show the answers ready.
    private func debugSelection(_ entries: [ArtistCouldBeEntry]) -> Set<String> {
        #if DEBUG
        guard Self.opensReview else { return [] }
        return Set(entries.filter { ArtistMatchFormatting.commonGround($0.facts)?.found == true }.map(\.id))
        #else
        return []
        #endif
    }

    /// The page's own artist, as the sheet's card at the top shows it.
    private var subject: ArtistMatchSubject {
        guard isServiceArtist else { return ArtistMatchSubject(library: artist, detail: detail) }
        let serviceID = DetailServicesRow.externalProviderID(of: artist.id, kind: .artist)
        return ArtistMatchSubject(
            artist, detail: detail,
            place: serviceID.map { ForYouFormatting.serviceProvider($0)?.name ?? $0 }
                ?? String(localized: "This artist"))
    }

    // MARK: - Rows

    private func provenRow(_ entry: ArtistCouldBeEntry) -> some View {
        Button {
            open(entry)
        } label: {
            HStack(spacing: 8) {
                ArtworkImage(url: entry.artworkURL, cornerRadius: 11, placeholder: .person)
                    .frame(width: 22, height: 22)
                Text("In your library as \(MediaTitleFormatting.artist(entry.name))")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens your artist")
    }

    /// Nothing is left to decide here, so it asks for nothing: it only says where the answers are.
    private func answersRow(_ answers: [ArtistMatchAnswer]) -> some View {
        Button {
            isReviewing = true
        } label: {
            HStack(spacing: 6) {
                Text("Your answers · \(answers.count)")
                    .font(.caption.weight(.medium))
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows which artists you said are the same, to change them")
    }

    // MARK: - Loading and answering

    private func load() async {
        let request = request
        #if DEBUG
        if Self.usesFixture {
            entries = ArtistCouldBeEntry.fixture(
                for: artist, isServiceArtist: isServiceArtist, covers: detail?.albums ?? [])
            proven = nil
            loadedFor = request
            if Self.opensReview { isReviewing = true }
            return
        }
        #endif
        guard let service else { return }
        // The server's first read of an artist asks the services for up to three seconds and goes on behind; an
        // empty answer is asked for once more.
        let opened = ContinuousClock.now
        var attempt = 0
        var linkCount: Int?
        while attempt < 2 {
            if attempt > 0 {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
            let sent = answersSent
            let found = await ArtistMatches.read(service, capabilities: request.capabilities, artist: artist)
            guard !Task.isCancelled, self.request == request, answersSent == sent else { return }
            guard let found else {
                attempt += 1
                continue
            }
            // Nobody is asked about an artist the server may yet prove by itself, for a minute at most.
            let waits = found.isChecking && opened.duration(to: .now) < .seconds(60)
            entries = waits ? [] : found.entries
            proven = found.proven
            answers = found.answers
            loadedFor = request
            tied(found.proven?.libraryArtistID)
            if let linkCount, linkCount != found.linkCount { answered() }
            linkCount = found.linkCount
            if waits {
                do { try await Task.sleep(for: ArtistMatches.checkPause) } catch { return }
                continue
            }
            attempt += 1
            #if DEBUG
            // Screenshots of a real server's candidates open the sheet as well (reading only: nothing is answered).
            if Self.opensReview, !found.entries.isEmpty { isReviewing = true }
            #endif
            if !found.entries.isEmpty || found.proven != nil || isServiceArtist { return }
        }
    }

    /// The server leaves out what a service was too slow to tell it (counts, covers, what the two share) rather
    /// than hold the page; opening the sheet asks once more, by which time it usually knows.
    private func refreshForReview() async {
        guard isReviewing, let service, loadedFor == request,
            entries.contains(where: \.lacksComparison)
        else { return }
        let request = request
        let sent = answersSent
        let found = await ArtistMatches.read(service, capabilities: request.capabilities, artist: artist)
        guard !Task.isCancelled, isReviewing, self.request == request, answersSent == sent, let found,
            !found.entries.isEmpty
        else { return }
        entries = found.entries
    }

    private func open(_ entry: ArtistCouldBeEntry) {
        router?.show(ArtistSummary(id: entry.id, name: entry.name, artworkURL: entry.artworkURL))
    }

    private func openAfterReview() {
        guard let entry = opensAfterReview else { return }
        opensAfterReview = nil
        open(entry)
    }

    /// Sends one answer per picked artist, side by side, and keeps the ones the server took. Returns what to tell
    /// the listener when any failed, or nil.
    private func answer(_ picked: [ArtistCouldBeEntry], same: Bool) async -> String? {
        guard !picked.isEmpty, !isChanging else { return nil }
        #if DEBUG
        if Self.usesFixture {
            entries.removeAll { entry in picked.contains { $0.id == entry.id } }
            if entries.isEmpty { isReviewing = false }
            return nil
        }
        #endif
        guard let service else { return String(localized: "Check your connection and try again.") }
        isChanging = true
        answersSent += 1
        defer {
            answersSent += 1
            isChanging = false
        }
        let request = request
        let results = await ArtistMatches.send(
            picked.map { ($0.id, $0.libraryArtistID, $0.serviceArtistID) }, same ? .same : .notSame, to: service)
        guard self.request == request else { return nil }
        let saved = picked.filter { results[$0.id] == .saved }
        if !saved.isEmpty {
            entries.removeAll { entry in saved.contains { $0.id == entry.id } }
            answers.removeAll { given in saved.contains { $0.id == given.id } }
            answers.insert(contentsOf: saved.map { ArtistMatchAnswer($0, isSame: same) }, at: 0)
            answered()
            if same, isServiceArtist, let first = picked.first(where: { entry in saved.contains { $0.id == entry.id } })
            {
                // Told they are one artist, this page is a proven one from here on, and the library's opens.
                proven = first
                tied(first.libraryArtistID)
                opensAfterReview = first
                isReviewing = false
            } else if entries.isEmpty {
                isReviewing = false
            }
        }
        return MatchAnswerResult.message(for: results.values)
    }

    /// Takes an answer back: the artist is undecided again, and listed to decide about where the server offers it.
    private func undo(_ given: ArtistMatchAnswer) async -> String? {
        guard !isChanging else { return nil }
        guard let service else { return String(localized: "Check your connection and try again.") }
        isChanging = true
        answersSent += 1
        defer {
            answersSent += 1
            isChanging = false
        }
        let request = request
        let results = await ArtistMatches.send(
            [(given.id, given.libraryArtistID, given.serviceArtistID)], .undo, to: service)
        guard self.request == request else { return nil }
        if results[given.id] == .saved {
            answers.removeAll { $0.id == given.id }
            answered()
            let found = await ArtistMatches.read(service, capabilities: request.capabilities, artist: artist)
            guard self.request == request else { return nil }
            if let found {
                entries = found.entries
                proven = found.proven
                if !isServiceArtist { answers = found.answers }
                tied(found.proven?.libraryArtistID)
            }
            if entries.isEmpty, answers.isEmpty { isReviewing = false }
        }
        return MatchAnswerResult.message(for: results.values)
    }
}

extension ArtistMatchAnswer {
    /// The answer just given about an artist.
    init(_ entry: ArtistCouldBeEntry, isSame: Bool) {
        self.init(
            id: entry.id, name: entry.name, artworkURL: entry.artworkURL, sourceID: entry.sourceID,
            sourceName: entry.sourceName, isSame: isSame, libraryArtistID: entry.libraryArtistID,
            serviceArtistID: entry.serviceArtistID)
    }
}

#if DEBUG
extension ArtistCouldBeEntry {
    /// Three made-up same-named artists for `-SongbirdDebugCouldBeFixture`: two that share music with the page's
    /// artist and one that shares only the name. Covers come from the page's own albums.
    static func fixture(
        for artist: ArtistSummary, isServiceArtist: Bool, covers: [AlbumSummary]
    ) -> [ArtistCouldBeEntry] {
        let titles = covers.prefix(4).map(\.title)
        let coverURLs = covers.prefix(4).map(\.artworkURL)
        if isServiceArtist {
            return [
                ArtistCouldBeEntry(
                    id: "fixture-library-artist", name: artist.name, artworkURL: artist.artworkURL, sourceName: nil,
                    reason: "Same name. No matched song or shared album yet.",
                    facts: AllstarrArtistFacts(
                        albumCount: 4, songCount: 7, genres: ["Hip-Hop"],
                        albums: titles.map { .init(title: $0) }, sharedAlbums: Array(titles.prefix(1))),
                    coverURLs: coverURLs, libraryArtistID: "fixture-library-artist", serviceArtistID: artist.id
                )
            ]
        }
        func entry(
            _ number: Int, _ source: String, _ name: String, picture: Bool, facts: AllstarrArtistFacts, covers: [URL?]
        ) -> ArtistCouldBeEntry {
            ArtistCouldBeEntry(
                id: "ext-fixture-artist-\(number)", name: artist.name, artworkURL: picture ? artist.artworkURL : nil,
                sourceID: source, sourceName: name, reason: "Same name. No matched song or shared album yet.",
                facts: facts, coverURLs: covers, libraryArtistID: artist.id,
                serviceArtistID: "ext-fixture-artist-\(number)"
            )
        }
        return [
            entry(
                1, "orbit", "Orbit", picture: true,
                facts: AllstarrArtistFacts(
                    albumCount: 38, songCount: 412, genres: ["Hip-Hop/Rap"], albums: titles.map { .init(title: $0) },
                    sharedAlbums: Array(titles.prefix(1))), covers: coverURLs),
            entry(
                2, "comet", "Comet", picture: true,
                facts: AllstarrArtistFacts(
                    albumCount: 41, songCount: 455, genres: ["Rap/Hip Hop"],
                    albums: titles.reversed().map { .init(title: $0) },
                    matchedSongs: 3), covers: coverURLs.reversed()),
            entry(
                3, "harbor", "Harbor", picture: false,
                facts: AllstarrArtistFacts(
                    albumCount: 1, songCount: 12, genres: ["Instrumental"], albums: [.init(title: "Type Beats Vol. 2")],
                    sharedAlbums: [], matchedSongs: 0), covers: [nil]),
        ]
    }
}
#endif
