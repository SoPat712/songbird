import Foundation
import LyricsKit
import ServerKit
import Translation

/// The playing song's translated lines for the Lock Screen and the car, while Translate Lyrics is on. Read from what
/// the player's lyrics page keeps, then from the server, then translated here where the language is on the device: iOS
/// offers a missing language only on a screen.
@MainActor
@Observable
final class LyricsActivityTranslations {
    nonisolated static let settingKey = "lyricsShowsTranslations"

    struct Subject: Equatable {
        let songID: String
        let accountID: UUID?
        let lyrics: Lyrics
        let isOffline: Bool
    }

    /// By the line's id.
    private(set) var lines: [Int: String] = [:]
    @ObservationIgnored private var subject: Subject?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// The song to translate, or nil for none.
    func follow(_ new: Subject?, accounts: AccountManager) {
        guard subject != new else { return }
        let changesLyrics = subject?.songID != new?.songID || subject?.lyrics != new?.lyrics
        subject = new
        task?.cancel()
        task = nil
        if changesLyrics, !lines.isEmpty { lines = [:] }
        guard let new else { return }
        let server = server(for: new, accounts: accounts)
        task = Task { [weak self] in
            await Self.translate(new, server: server) { translations in
                guard let self, self.subject == new, !Task.isCancelled else { return }
                let ids = new.lyrics.lines.map(\.id)
                let found = translations.compactMap { index, text in
                    ids.indices.contains(index) ? (ids[index], text) : nil
                }
                self.lines = Dictionary(found) { first, _ in first }
            }
        }
    }

    private struct Server: Sendable {
        let service: AllstarrService
        /// What tells one release from the next, since the version alone stays the same across some.
        let build: String?
    }

    private func server(for subject: Subject, accounts: AccountManager) -> Server? {
        guard !subject.isOffline, let accountID = subject.accountID,
            let capabilities = accounts.capabilities[accountID], capabilities.supports(.lyricsTranslation),
            let connection = accounts.musicConnection(for: accountID)?.jellyfin, connection.isAllstarr
        else { return nil }
        return Server(
            service: AllstarrService(connection: connection, capabilities: capabilities),
            build: capabilities.build ?? capabilities.serverVersion)
    }

    private nonisolated static func translate(
        _ subject: Subject, server: Server?, show: @escaping @MainActor ([Int: String]) -> Void
    ) async {
        let lines = subject.lyrics.lines.map(\.text)
        let key = LyricsTranslationCacheKey(
            songID: subject.songID, targetLanguage: LyricsTranslationDetection.targetLanguage(),
            accountID: subject.accountID)
        let cache = LyricsTranslationCache.shared
        let prepared = await cache.preparation(for: key, lines: lines)
        let kept = prepared.translations.map { prepared.plan.expanding($0, over: lines) } ?? [:]
        var fromServer = prepared.serverTranslations ?? [:]
        await show(kept.merging(fromServer) { _, server in server })
        if prepared.serverTranslations == nil, let server {
            fromServer =
                (try? await cache.serverTranslations(for: key, lines: lines, serverVersion: server.build) {
                    guard
                        let response = try await server.service.lyricsTranslation(
                            trackId: key.songID, to: key.targetLanguage)
                    else { return [:] }
                    return LyricsTranslationMapping.translations(
                        from: response.lines.map { (index: $0.index, source: $0.source, text: $0.text) }, over: lines)
                }) ?? [:]
            await show(kept.merging(fromServer) { _, server in server })
        }
        guard prepared.translations == nil, prepared.isAvailable, !Task.isCancelled else { return }
        let plan = prepared.plan.excluding(fromServer, over: lines)
        guard plan.hasTranslatableLines else { return }
        let target = Locale.Language(identifier: plan.targetLanguage)
        var found: [Int: String] = [:]
        var isComplete = true
        for group in plan.groups {
            guard let source = group.sourceLanguage.map({ Locale.Language(identifier: $0) }),
                await LanguageAvailability().status(from: source, to: target) == .installed
            else {
                isComplete = false
                continue
            }
            let session = TranslationSession(installedSource: source, target: target)
            let requests = group.lines.map {
                TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.index))
            }
            guard let responses = try? await session.translations(from: requests), !Task.isCancelled else {
                isComplete = false
                continue
            }
            found.merge(
                plan.translations(
                    from: responses.map { (clientIdentifier: $0.clientIdentifier, targetText: $0.targetText) })
            ) { _, new in new }
        }
        let expanded = plan.expanding(found, over: lines)
        guard !expanded.isEmpty, !Task.isCancelled else { return }
        await show(expanded.merging(fromServer) { _, server in server })
        if isComplete { try? await cache.store(expanded, for: key, lines: lines) }
    }
}
