import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// What somebody said about a service artist and one of the library, which can be taken back: their own answers, and
/// the ones the server's admin gave for everyone.
struct ArtistMatchAnswer: Identifiable, Equatable {
    /// The id the service artist's page opens by.
    let id: String
    let name: String
    let artworkURL: URL?
    /// The service the other artist is on; nil when the other artist is the library's.
    let sourceID: String?
    let sourceName: String?
    let isSame: Bool
    let libraryArtistID: String
    let serviceArtistID: String
}

/// The artists sharing one artist's name, as the server knows them: the ones to decide about, and the ones decided.
struct ArtistMatches: Equatable {
    var entries: [ArtistCouldBeEntry] = []
    /// The library artist a service artist is proven to be.
    var proven: ArtistCouldBeEntry?
    /// Only for a library artist: the server doesn't tell a service artist's answers.
    var answers: [ArtistMatchAnswer] = []
    /// The server is still comparing, so what is undecided now may settle by itself.
    var isChecking = false
    /// How many service artists the server knows to be this one.
    var linkCount = 0

    /// Between two reads while the server compares.
    static let checkPause: Duration = .seconds(3)

    /// Nil when the server didn't answer, which isn't the same as nothing to decide.
    static func read(
        _ service: AllstarrService, capabilities: AllstarrCapabilities?, artist: ArtistSummary
    ) async -> ArtistMatches? {
        do { return try await answer(service, capabilities: capabilities, artist: artist) } catch { return nil }
    }

    private static func answer(
        _ service: AllstarrService, capabilities: AllstarrCapabilities?, artist: ArtistSummary
    ) async throws -> ArtistMatches {
        if artist.id.hasPrefix("ext-") {
            guard capabilities?.supports(.artistIdentity) == true,
                let identity = try await service.artistIdentity(serviceArtistID: artist.id)
            else { return ArtistMatches() }
            func entry(_ other: AllstarrArtistIdentity.LibraryArtist) -> ArtistCouldBeEntry {
                ArtistCouldBeEntry(
                    id: other.libraryId, name: other.name, artworkURL: service.artistImageURL(other.artworkPath),
                    sourceName: nil, reason: other.reason, facts: other.facts,
                    coverURLs: other.facts.albums.map { service.coverURL($0.artworkPath) },
                    libraryArtistID: other.libraryId, serviceArtistID: artist.id
                )
            }
            return ArtistMatches(entries: identity.couldBe.map(entry), proven: identity.libraryArtist.map(entry))
        }
        guard capabilities?.supports(.artistCandidates) == true, !artist.id.hasPrefix("art_"),
            let links = try await service.artistLinks(libraryArtistID: artist.id)
        else { return ArtistMatches() }
        let entries = links.candidates.map { candidate in
            ArtistCouldBeEntry(
                id: candidate.pageID, name: candidate.name,
                artworkURL: service.artistImageURL(candidate.artworkPath),
                sourceID: candidate.source, sourceName: candidate.sourceName, reason: candidate.reason,
                facts: candidate.facts, coverURLs: candidate.facts.albums.map { service.coverURL($0.artworkPath) },
                libraryArtistID: artist.id, serviceArtistID: candidate.pageID
            )
        }
        let answers = answered(links, artist: artist).map { link, isSame in
            ArtistMatchAnswer(
                id: link.pageID, name: artist.name,
                artworkURL: service.artistImageURL("/Items/\(link.pageID)/Images/Primary"), sourceID: link.source,
                sourceName: link.sourceName, isSame: isSame, libraryArtistID: artist.id,
                serviceArtistID: link.pageID)
        }
        return ArtistMatches(
            entries: entries, answers: answers, isChecking: links.checking, linkCount: links.links.count)
    }

    /// The links a person made or refused, "not the same" first: those are seen nowhere else. What songs or albums
    /// prove isn't an answer, and there is nothing to take back.
    static func answered(_ links: AllstarrArtistLinks, artist: ArtistSummary) -> [(AllstarrArtistLink, Bool)] {
        links.notSame.map { ($0, false) } + links.links.filter { $0.basis == .fix }.map { ($0, true) }
    }

    /// Sends one answer per pair, side by side, and returns how each went.
    static func send(
        _ pairs: [(id: String, library: String, service: String)], _ change: MatchChange,
        to service: AllstarrService
    ) async -> [String: MatchAnswerResult] {
        let byID = Dictionary(pairs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return await MatchAnswerResult.collect(Array(byID.keys)) { id in
            guard let pair = byID[id] else { return }
            let links =
                change == .undo
                ? try await service.clearArtistLink(libraryArtistID: pair.library, serviceArtistID: pair.service)
                : try await service.setArtistLink(
                    libraryArtistID: pair.library, serviceArtistID: pair.service, same: change == .same)
            // The server no longer knows one of the two, so nothing was saved.
            guard links != nil else { throw AllstarrServiceError.notFound }
        }
    }
}

/// The review sheet for one of the library's artists, opened from outside its page: it reads the artist and everyone
/// of that name itself.
struct ArtistMatchReview: View {
    let artist: ArtistSummary
    /// The listener answered, so the server shows other artists together now.
    let answered: @MainActor () -> Void
    @Environment(AccountManager.self) private var accounts
    @Environment(BrowseRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var detail: ArtistDetail?
    @State private var matches = ArtistMatches()
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var isChanging = false
    /// Grows with every answer, so what the server said before one doesn't bring the answered artist back.
    @State private var answersSent = 0

    private var service: AllstarrService? {
        guard let connection = accounts.currentConnection, connection.isAllstarr else { return nil }
        return AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
    }

    var body: some View {
        ArtistMatchSheet(
            subject: ArtistMatchSubject(library: artist, detail: detail), entries: matches.entries,
            answers: matches.answers, isServiceArtist: false, isChanging: isChanging, isLoading: isLoading,
            loadFailed: loadFailed,
            answer: { picked, same in
                await send(picked.map { ($0.id, $0.libraryArtistID, $0.serviceArtistID) }, same ? .same : .notSame)
            },
            undo: { answer in await send([(answer.id, answer.libraryArtistID, answer.serviceArtistID)], .undo) },
            open: { entry in
                dismiss()
                router.show(ArtistSummary(id: entry.id, name: entry.name, artworkURL: entry.artworkURL))
            }
        )
        .task { await load() }
        .task {
            detail = try? await accounts.currentMusicConnection?.musicLibrary.artist(id: artist.id)
        }
    }

    private func load() async {
        guard let service else { return isLoading = false }
        let capabilities = accounts.currentCapabilities
        let opened = ContinuousClock.now
        // The server asks the services behind its first answer, and leaves out what one was too slow to tell.
        var attempt = 0
        while attempt < 2 {
            if attempt > 0 {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
            let sent = answersSent
            let found = await ArtistMatches.read(service, capabilities: capabilities, artist: artist)
            guard !Task.isCancelled, !isChanging, answersSent == sent else { break }
            loadFailed = found == nil && matches == ArtistMatches()
            // Asked for by hand, the artists show after half a minute even if the server goes on comparing.
            if found?.isChecking == true, opened.duration(to: .now) < .seconds(30) {
                do { try await Task.sleep(for: ArtistMatches.checkPause) } catch { return }
                continue
            }
            attempt += 1
            guard let found else { continue }
            if matches == ArtistMatches() || !found.entries.isEmpty { matches = found }
            if !found.entries.isEmpty { isLoading = false }
            if !found.entries.isEmpty, !found.entries.contains(where: \.lacksComparison) { break }
        }
        isLoading = false
    }

    private func send(
        _ pairs: [(id: String, library: String, service: String)], _ change: MatchChange
    ) async -> String? {
        guard !pairs.isEmpty, !isChanging else { return nil }
        guard let service else { return String(localized: "Check your connection and try again.") }
        isChanging = true
        answersSent += 1
        defer {
            answersSent += 1
            isChanging = false
        }
        let results = await ArtistMatches.send(pairs, change, to: service)
        if results.values.contains(.saved) {
            let saved = Set(results.filter { $0.value == .saved }.keys)
            if let found = await ArtistMatches.read(
                service, capabilities: accounts.currentCapabilities, artist: artist)
            {
                matches = found
            } else {
                matches.entries.removeAll { saved.contains($0.id) }
                matches.answers.removeAll { saved.contains($0.id) }
            }
            answered()
            if matches.entries.isEmpty, change != .undo || matches.answers.isEmpty { dismiss() }
        }
        return MatchAnswerResult.message(for: results.values)
    }
}
