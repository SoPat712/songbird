import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// "Share" in a song's menu: a link to the song at one of the services that have it, its name, or its lyrics.
struct ShareSongMenu: View {
    let song: LibraryTrack
    /// Whether the server can say which services have the song.
    let hasLinks: Bool
    let present: @MainActor (SongMenuPresentation) -> Void
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    private var links: SongShareLinks { .shared }

    var body: some View {
        Menu {
            if hasLinks { Section { services } }
            // The row that never changes: rows that trade places as the answer comes in count as appearing again, and
            // a failed request would start the next one for as long as the menu is open.
            ShareLink(item: SongWords.text(song.track)) { Label("Song and Artist", systemImage: "textformat") }
                .onAppear {
                    if hasLinks { links.load(song.id, accounts: accounts, factsStore: factsStore) }
                }
            LyricsPictureMenuButton(song: song, present: present)
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
    }

    @ViewBuilder
    private var services: some View {
        switch links.state(of: song.id) {
        case .loading:
            Text("Looking for links…")
        case .failed:
            Text("Couldn't load links")
        case .loaded(let found) where found.isEmpty:
            Text("No links for this song")
        case .loaded(let found):
            ForEach(found, id: \.url) { link in
                ShareLink(item: link.url) {
                    Label {
                        Text(verbatim: link.name)
                    } icon: {
                        links.marks.mark(of: SongShareLinks.provider(of: link))
                    }
                }
            }
        }
    }
}

/// A song's name and artist, to share where there is no link.
enum SongWords {
    static func text(_ track: PlayableTrack) -> String {
        String(localized: "\(MediaTitleFormatting.song(track.title)) by \(MediaTitleFormatting.artist(track.artist))")
    }
}

/// The links of the song whose Share was opened last. A menu is built anew each time it opens.
@MainActor
@Observable
private final class SongShareLinks {
    static let shared = SongShareLinks()

    enum State {
        case loading, failed
        case loaded([AllstarrShareLink])
    }

    let marks = ServiceMenuMarks()
    private var trackId: String?
    private var accountId: UUID?
    private var state = State.loading
    @ObservationIgnored private var request: Task<Void, Never>?

    func state(of trackId: String) -> State { self.trackId == trackId ? state : .loading }

    func load(_ trackId: String, accounts: AccountManager, factsStore: ItemFactsStore?) {
        guard let connection = accounts.currentConnection else { return }
        if accountId != accounts.currentAccountId {
            accountId = accounts.currentAccountId
            marks.forget()
        } else if self.trackId == trackId, case .loaded = state {
            return
        }
        self.trackId = trackId
        state = .loading
        request?.cancel()
        let service = AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
        request = Task {
            let links = try? await service.shareLinks(for: trackId)
            guard !Task.isCancelled else { return }
            state = links.map(State.loaded) ?? .failed
            await marks.load((links ?? []).map(Self.provider), from: factsStore)
        }
    }

    static func provider(of link: AllstarrShareLink) -> AllstarrProvider {
        DetailServicesRow.serviceProvider(id: link.provider, name: link.name)
    }
}
