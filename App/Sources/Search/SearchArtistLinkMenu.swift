import ServerKit
import SongbirdModels
import SwiftUI

extension EnvironmentValues {
    /// Runs the search again, after a fix changed which artists the server shows together.
    var searchRefresh: (@MainActor () -> Void)? {
        get { self[SearchRefreshKey.self] }
        set { self[SearchRefreshKey.self] = newValue }
    }
    /// Opens the sheet that compares one of the library's artists with everyone of that name.
    var searchArtistReview: (@MainActor (ArtistSummary) -> Void)? {
        get { self[SearchArtistReviewKey.self] }
        set { self[SearchArtistReviewKey.self] = newValue }
    }
}

private struct SearchRefreshKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

private struct SearchArtistReviewKey: EnvironmentKey {
    static let defaultValue: (@MainActor (ArtistSummary) -> Void)? = nil
}

/// "Same artist?" on a service artist that shares a name with one of the listener's library artists but isn't
/// joined to it, and "Not the same" on each service a library artist was joined to. Only on
/// servers with artist links; everything else keeps its row as it was.
///
/// The question opens the review sheet rather than joining at once: the row stands for everyone of that name on up to
/// nine services, who can be several people, and a join tied only the first of them, which looked like nothing had
/// happened.
struct SearchArtistLinkMenu: ViewModifier {
    let hit: SearchHit
    let origin: SearchResultOrigin?

    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.searchRefresh) private var refresh
    @Environment(\.searchArtistReview) private var review
    @State private var isChanging = false
    @State private var failure: String?
    @State private var failureFeedback = 0
    @State private var doneFeedback = 0

    /// Whether the server joins and splits artists. Read in the body, so it must not build the service: that made a
    /// service and its icon cache on disk for every search row each time the rows were drawn.
    private var canLink: Bool {
        accounts?.currentConnection != nil && accounts?.currentCapabilities?.supports(.artistLinks) == true
    }

    /// Made only when a link is changed.
    private var service: AllstarrService? {
        guard canLink, let accounts, let connection = accounts.currentConnection else { return nil }
        return AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
    }

    private var artistID: String? {
        guard case .artist(let artist) = hit else { return nil }
        return artist.id
    }

    /// The library artists this service artist may be.
    private var namesakes: [SearchNamesake] {
        guard let artistID, artistID.hasPrefix("ext-") else { return [] }
        return origin?.source.namesakes ?? []
    }

    /// The services this library artist was joined to; a service artist joined to another service can't be split here.
    private var linked: [(name: String, id: String)] {
        guard let artistID, !artistID.hasPrefix("ext-"), let origin else { return [] }
        return zip(origin.source.alsoOn, origin.alsoOn).compactMap { source, provider in
            guard let id = source.itemID, id.hasPrefix("ext-") else { return nil }
            return (provider.name, id)
        }
    }

    func body(content: Content) -> some View {
        if canLink, !namesakes.isEmpty || !linked.isEmpty {
            content
                .contextMenu {
                    ForEach(namesakes, id: \.id) { namesake in
                        Button {
                            review?(ArtistSummary(id: namesake.id, name: namesake.name))
                        } label: {
                            Label(
                                String(
                                    localized: "Same Artist as Your “\(namesake.name)”?",
                                    comment:
                                        "Opens a sheet that compares streaming artists with the library artist of the same name."
                                ),
                                systemImage: "link"
                            )
                        }
                    }
                    ForEach(linked, id: \.id) { link in
                        Button {
                            split(from: link.id)
                        } label: {
                            Label(
                                String(
                                    localized: "Not the Same as the \(link.name) Artist",
                                    comment:
                                        "Splits a wrongly joined streaming artist, such as Not the Same as the Orbit Artist."
                                ),
                                systemImage: "personalhotspot.slash"
                            )
                        }
                        .disabled(isChanging)
                    }
                }
                .sensoryFeedback(.success, trigger: doneFeedback)
                .sensoryFeedback(.error, trigger: failureFeedback)
                .alert(
                    String(localized: "Couldn't change the artist"),
                    isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
                ) {
                    Button("OK", role: .cancel) { failure = nil }
                } message: {
                    Text(failure ?? "")
                }
        } else {
            content
        }
    }

    private func split(from serviceID: String) {
        guard let library = artistID, let service, !isChanging else { return }
        isChanging = true
        Task { @MainActor in
            defer { isChanging = false }
            do {
                // The server no longer knows one of the two, so nothing was saved.
                guard
                    try await service.setArtistLink(
                        libraryArtistID: library, serviceArtistID: serviceID, same: false) != nil
                else { throw AllstarrServiceError.notFound }
                doneFeedback += 1
                refresh?()
            } catch AllstarrLinkError.householdFix {
                failureFeedback += 1
                failure = String(localized: "Your server's admin set this one. Ask them to change it.")
            } catch {
                failureFeedback += 1
                failure = String(localized: "Check your connection and try again.")
            }
        }
    }
}
