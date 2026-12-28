import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct ArtistSongsView: View {
    let page: ArtistSongsPage
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var model = ArtistSongsModel()
    @State private var selection = SongSelection()
    @State private var words = ""
    @State private var isFinding = false
    @State private var hasOpened = false
    @AppStorage(ArtistSongSort.key) private var sort = ArtistSongSort.popular
    @Environment(\.pageMargin) private var pageMargin

    private var name: String { MediaTitleFormatting.artist(page.artist.name) }
    private var isTyping: Bool { !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let source = accounts.currentLibrarySource
        let connection = accounts.currentMusicConnection
        let isOffline = OfflinePages.isOffline(accounts: accounts)
        let listed = sort.sorted(model.songs)
        let shown = isTyping ? model.matches(words, in: listed) : listed
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LibraryPageHeader(
                    title: String(localized: "\(name) · Songs"), count: model.isLoading ? nil : shown.count,
                    spokenCount: HomeFormatting.songCount(shown.count))
                SongColumns(items: shown) { index, song in
                    ArtistSongRow(song: song, number: nil, albumLine: albumLine(song)) {
                        play(index, in: shown)
                    }
                    .modifier(LovedSongMark(song: song, gutterWidth: pageMargin))
                    .songContextMenu(song, swipeGutter: pageMargin)
                    .fixedSize(horizontal: false, vertical: true)
                }
                footer(shown, isOffline: isOffline)
            }
            .padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color(.systemBackground))
        .searchable(
            text: $words, isPresented: $isFinding, placement: .navigationBarDrawer(displayMode: .always),
            prompt: String(localized: "Find a song by \(name)")
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                LibrarySortMenu("Sort songs", currentChoice: sort.name) {
                    CoverMenuChoices(
                        title: "Sort by", selection: $sort, choices: ArtistSongSort.allCases, name: \.name)
                }
            }
        }
        .navigationTitle(String(localized: "\(name) · Songs"))
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
        .songSelectionHost(selection, songs: shown)
        .environment(\.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil)
        .task(id: ArtistLoad(source: source, isOffline: isOffline)) {
            // A new address or music library is the same artist's page; another account's isn't.
            guard source.accountID == page.source.accountID else {
                dismiss()
                return
            }
            await model.load(page, library: isOffline ? nil : connection?.musicLibrary, source: source)
        }
        .task(id: ArtistSongsSearch(words: words, isOffline: isOffline)) {
            await model.find(
                words, page: page, connection: isOffline ? nil : connection?.jellyfin,
                capabilities: accounts.currentCapabilities)
        }
        .onAppear {
            guard !hasOpened else { return }
            hasOpened = true
            isFinding = page.findsAtOnce
        }
    }

    @ViewBuilder
    private func footer(_ shown: [LibraryTrack], isOffline: Bool) -> some View {
        if isTyping, model.isFinding || model.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .accessibilityLabel("Finding songs")
        } else if isTyping, shown.isEmpty {
            VStack(spacing: 4) {
                Text("No song by \(name) with these words")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    SearchHandoff.shared.open("\(name) \(words)")
                } label: {
                    Text("Search for \(name) \(words)")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(20)
        } else if !isTyping, model.isLoading {
            ShimmerSkeleton(showsTitle: false, wideCount: 12)
                .padding(.horizontal, pageMargin)
                .accessibilityLabel("Loading songs")
        } else if !isTyping, !page.services.isEmpty, !isOffline {
            // The list ends where a service's list of popular songs does, which looks like the end of all there is.
            Text("Not here? Type its name above.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
    }

    private func albumLine(_ song: LibraryTrack) -> String? {
        MediaTitleFormatting.knownAlbum(song.track.album)
    }

    /// A tap in the list plays the list from there. A song that was looked for plays now and leaves the queue as it is,
    /// as one picked in Search does.
    private func play(_ index: Int, in shown: [LibraryTrack]) {
        guard shown.indices.contains(index) else { return }
        let context = QueueContext(
            kind: .artist, id: page.artist.id, title: String(localized: "\(name) · Songs"))
        var tracks = shown.map(\.track)
        var start: Int? = index
        if OfflinePages.isOffline(accounts: accounts) {
            // The connection can go while the page is open, with songs in its list that aren't on the phone.
            guard
                let here = OfflinePages.onPhone(tracks, startingAt: index, accountID: accounts.currentAccountId)
            else { return }
            tracks = here.tracks
            start = here.start
        }
        if isTyping {
            player.playNow(shown[index].track, context: context)
        } else {
            player.play(tracks, startingAt: start, context: context, shuffle: false)
        }
    }
}

private struct ArtistSongsSearch: Hashable {
    let words: String
    let isOffline: Bool
}
