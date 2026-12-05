import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// An artist that might be the one on this page, where the server can't prove it either way: a same-named service
/// artist beside a library artist, or a library artist beside a service one (Allstarr's `candidates` and `couldBe`,
/// 2026-11-19). The listener settles it with Same Artist or Not the Same.
struct ArtistCouldBeEntry: Identifiable, Equatable {
    /// The id the other artist's page opens by.
    let id: String
    let name: String
    let artworkURL: URL?
    /// The service the other artist is on; nil when the other artist is the library's.
    let sourceName: String?
    let reason: String?
    let libraryArtistID: String
    let serviceArtistID: String
}

/// Under an artist page's services:
/// - a card that asks, where nothing proves or rules out a same-named artist. One card at a time, however many
///   there are to check: seven services listed one under another had already pushed the music off the screen;
/// - on a service artist proven to be one of the listener's, a line that opens the library artist. Every place the
///   artist is goes in the services line above it, which `tied` tells the page to list.
struct ArtistCouldBeSection: View {
    let artist: ArtistSummary
    /// The library artist a service artist is proven to be, or nil; set again on every load.
    var tied: @MainActor (String?) -> Void = { _ in }
    /// The listener answered, so the artist's services have changed.
    var answered: @MainActor () -> Void = {}
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entries: [ArtistCouldBeEntry] = []
    @State private var proven: ArtistCouldBeEntry?
    @State private var loadedFor: Request?
    @State private var isChanging = false
    @State private var failure: String?

    private struct Request: Hashable {
        let artistID: String
        let source: LibrarySourceID
        let capabilities: AllstarrCapabilities?
        /// Only the made-up entry of test builds words itself with the page's own name, which can arrive late.
        var fixtureName = ""
    }

    private var request: Request {
        var request = Request(artistID: artist.id, source: LibrarySourceID(
            accountID: accounts?.currentAccountId, musicConnection: accounts?.currentMusicConnection
        ), capabilities: accounts?.currentCapabilities)
        #if DEBUG
        if Self.usesFixture { request.fixtureName = artist.name }
        #endif
        return request
    }

    #if DEBUG
    /// `-SongbirdDebugCouldBeFixture`: one made-up entry on every artist page, to draw the card without a server
    /// that has an unproven pair.
    private static let usesFixture = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugCouldBeFixture")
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
        VStack(alignment: .leading, spacing: 10) {
            if let provenLine { provenRow(provenLine) }
            if let entry = shown.first {
                card(entry, remaining: shown.count - 1)
                    .id(entry.id)
                    .transition(.opacity)
            }
        }
        .padding(.top, shown.isEmpty && provenLine == nil ? 0 : 10)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: shown)
        .task(id: request) { await load() }
        .alert("Couldn't save that", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    // MARK: - Rows

    private func card(_ entry: ArtistCouldBeEntry, remaining: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { open(entry) } label: {
                HStack(spacing: 12) {
                    ArtworkImage(url: entry.artworkURL, cornerRadius: 22, placeholder: .person)
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isServiceArtist
                            ? String(localized: "This may be \(MediaTitleFormatting.artist(entry.name)) in your library")
                            : String(localized: "Could be the same artist"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if !isServiceArtist {
                            Text([MediaTitleFormatting.artist(entry.name), entry.sourceName].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let reason = entry.reason {
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    RowChevron()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isServiceArtist ? "Opens your artist" : "Opens their page")
            HStack(spacing: 10) {
                Button { answer(entry, same: true) } label: {
                    Text("Same Artist")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SongbirdColor.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(SongbirdColor.accent, in: .capsule)
                        .contentShape(.capsule)
                }
                Button { answer(entry, same: false) } label: {
                    Text("Not the Same")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(Color(.tertiarySystemBackground), in: .capsule)
                        .contentShape(.capsule)
                }
            }
            .buttonStyle(.plain)
            .disabled(isChanging)
            if remaining > 0 {
                Text("^[\(remaining) more](inflect: true) to check after this one")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.card))
    }

    private func provenRow(_ entry: ArtistCouldBeEntry) -> some View {
        Button { open(entry) } label: {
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

    // MARK: - Loading and answering

    private func load() async {
        let request = request
        #if DEBUG
        if Self.usesFixture {
            entries = [ArtistCouldBeEntry(
                id: isServiceArtist ? "fixture-library-artist" : "ext-fixture-artist-1", name: artist.name, artworkURL: artist.artworkURL,
                sourceName: isServiceArtist ? nil : "Apple Music", reason: "Same name. No matched song or shared album yet.",
                libraryArtistID: isServiceArtist ? "fixture-library-artist" : artist.id,
                serviceArtistID: isServiceArtist ? artist.id : "ext-fixture-artist-1"
            )]
            proven = nil
            loadedFor = request
            return
        }
        #endif
        guard let service else { return }
        // The server's first read of an artist asks the services for up to three seconds and goes on behind; an
        // empty answer is asked for once more.
        for attempt in 0..<2 {
            if attempt > 0 {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
            let found = await read(service, request: request)
            guard !Task.isCancelled, self.request == request else { return }
            entries = found.entries
            proven = found.proven
            loadedFor = request
            tied(found.proven?.libraryArtistID)
            if !found.entries.isEmpty || found.proven != nil || isServiceArtist { return }
        }
    }

    private func read(_ service: AllstarrService, request: Request) async -> (entries: [ArtistCouldBeEntry], proven: ArtistCouldBeEntry?) {
        if isServiceArtist {
            guard request.capabilities?.supports(.v2ArtistIdentity) == true,
                  let identity = try? await service.artistIdentity(serviceArtistID: artist.id) else { return ([], nil) }
            func entry(_ other: AllstarrArtistIdentity.LibraryArtist) -> ArtistCouldBeEntry {
                ArtistCouldBeEntry(
                    id: other.libraryId, name: other.name, artworkURL: service.artistImageURL(other.artworkPath),
                    sourceName: nil, reason: other.reason, libraryArtistID: other.libraryId, serviceArtistID: artist.id
                )
            }
            return (identity.couldBe.map(entry), identity.libraryArtist.map(entry))
        }
        guard request.capabilities?.supports(.v2ArtistCandidates) == true, !artist.id.hasPrefix("art_"),
              let links = try? await service.artistLinks(libraryArtistID: artist.id) else { return ([], nil) }
        return (links.candidates.map { candidate in
            ArtistCouldBeEntry(
                id: candidate.pageID, name: candidate.name, artworkURL: service.artistImageURL(candidate.artworkPath),
                sourceName: candidate.sourceName, reason: candidate.reason,
                libraryArtistID: artist.id, serviceArtistID: candidate.pageID
            )
        }, nil)
    }

    private func open(_ entry: ArtistCouldBeEntry) {
        router?.show(ArtistSummary(id: entry.id, name: entry.name, artworkURL: entry.artworkURL))
    }

    private func answer(_ entry: ArtistCouldBeEntry, same: Bool) {
        guard let service, !isChanging else { return }
        isChanging = true
        let request = request
        Task { @MainActor in
            defer { isChanging = false }
            do {
                _ = try await service.setArtistLink(
                    libraryArtistID: entry.libraryArtistID, serviceArtistID: entry.serviceArtistID, same: same
                )
                guard self.request == request else { return }
                entries.removeAll { $0.id == entry.id }
                answered()
                guard same, isServiceArtist else { return }
                // Told they are one artist, this page is a proven one from here on, and the library's opens.
                proven = entry
                tied(entry.libraryArtistID)
                open(entry)
            } catch AllstarrArtistLinkError.householdFix {
                failure = String(localized: "Your household's admin set this one. Ask them to change it.")
            } catch {
                failure = String(localized: "Check your connection and try again.")
            }
        }
    }
}
