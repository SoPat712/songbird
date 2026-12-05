import SongbirdModels
import ServerKit
import SwiftUI

/// Asks once per account which music libraries to show, when its server shares more than one.
/// It waits on the main screen while Now Playing or another sheet is up.
struct MusicLibraryPrompt: ViewModifier {
    let isBlocked: Bool
    @Environment(AccountManager.self) private var accounts
    @State private var pending: MusicLibraryQuestion?
    @State private var shown: MusicLibraryQuestion?
    @State private var answer: [MusicLibrary] = []

    func body(content: Content) -> some View {
        content
            .task(id: LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection)) {
                await check()
            }
            .onChange(of: MusicLibraryPromptState(question: pending?.id, isBlocked: isBlocked), initial: true) {
                guard !isBlocked, shown == nil, let pending, pending.accountID == accounts.currentAccountId else { return }
                answer = []
                shown = pending
            }
            .sheet(item: $shown, onDismiss: finish) { question in
                MusicLibraryChoiceSheet(libraries: question.libraries) { choice in
                    answer = choice
                    shown = nil
                }
            }
    }

    /// Lists the server's music libraries when the account hasn't been asked, or to check that its
    /// chosen libraries are still there.
    private func check() async {
        #if DEBUG
        // Tour routes capture their own screens; fixture-library-choice shows this sheet.
        if UITestSupport.route != nil { return }
        #endif
        if shown == nil, pending?.accountID != accounts.currentAccountId { pending = nil }
        guard accounts.musicFeatures.showsMusicFolders else { pending = nil; return }
        guard let accountId = accounts.currentAccountId, let account = accounts.currentAccount,
              let connection = accounts.currentMusicConnection,
              !account.hasAskedForMusicLibrary || !account.musicLibraries.isEmpty,
              let libraries = try? await connection.musicLibrary.musicLibraries(),
              !Task.isCancelled, accounts.currentAccountId == accountId else { return }
        if await accounts.reconcileMusicLibraries(with: libraries, for: accountId), shown == nil {
            pending = MusicLibraryQuestion(accountID: accountId, libraries: libraries)
        }
    }

    /// However the sheet closes, the account has been asked; closing it without Continue keeps every library.
    private func finish() {
        guard let question = pending else { return }
        pending = nil
        let choice = answer
        Task { try? await accounts.chooseMusicLibraries(choice, for: question.accountID) }
    }
}

struct MusicLibraryQuestion: Identifiable {
    let id = UUID()
    let accountID: UUID
    let libraries: [MusicLibrary]
}

private struct MusicLibraryPromptState: Equatable {
    let question: UUID?
    let isBlocked: Bool
}
