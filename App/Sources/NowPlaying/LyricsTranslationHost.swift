import DesignSystem
import LyricsKit
import OSLog
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import Translation
import UIKit

/// Owns the cold translation work independently of the display-frame lyric timelines.
struct LyricsTranslationHost: View {
    let lyrics: Lyrics
    let songID: String
    let accountID: UUID?
    let isEnabled: Bool
    let showsTranslations: Bool
    let usesFakeTranslator: Bool
    let onAvailabilityChange: @MainActor (Bool) -> Void
    let onTranslationsChange: @MainActor ([Int: String]) -> Void
    let onPhaseChange: @MainActor (LyricsTranslationPhase) -> Void

    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var downloads = DownloadManager.shared
    @State private var targetLanguage = LyricsTranslationDetection.targetLanguage()
    @State private var currentInput: Input?
    @State private var supportedInput: Input?
    @State private var supportedPlan: LyricsTranslationPlan?
    @State private var batch: LyricsTranslationBatch?
    @State private var remainingGroups: [LyricsTranslationPlan.Group] = []
    @State private var batchTranslations: [Int: String] = [:]
    @State private var serverTranslations: [Int: String] = [:]
    @State private var batchHadFailure = false
    @State private var revision = UUID()
    /// Raised when the server's translations changed on a later read, so the song is prepared again with them.
    @State private var serverRefresh = 0

    private struct Input: Equatable, Sendable {
        let key: LyricsTranslationCacheKey
        let lyrics: Lyrics
        let usesFakeTranslator: Bool
    }

    private struct Request: Equatable, Sendable {
        let input: Input
        let isEnabled: Bool
        let showsTranslations: Bool
        let server: Server?
        let isOffline: Bool
    }

    /// One preparation: the request, and again whenever the server's translations turn out to have changed.
    private struct Work: Equatable, Sendable {
        let request: Request
        let serverRefresh: Int
    }

    private struct Server: Equatable, Sendable {
        let connection: JellyfinConnection
        let capabilities: AllstarrCapabilities

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.connection.baseURL == rhs.connection.baseURL
                && lhs.connection.userId == rhs.connection.userId
                && lhs.connection.deviceId == rhs.connection.deviceId
                && lhs.connection.credentialGeneration == rhs.connection.credentialGeneration
                && lhs.capabilities == rhs.capabilities
        }
    }

    private var server: Server? {
        guard !usesFakeTranslator, let accountID, let accounts,
            let capabilities = accounts.capabilities[accountID], capabilities.supports(.lyricsTranslation),
            let connection = accounts.musicConnection(for: accountID)?.jellyfin, connection.isAllstarr
        else { return nil }
        return Server(connection: connection, capabilities: capabilities)
    }

    private var request: Request {
        let target: String
        #if DEBUG
        target = usesFakeTranslator && Self.fileTranslations == nil ? "en" : targetLanguage
        #else
        target = targetLanguage
        #endif
        return Request(
            input: Input(
                key: LyricsTranslationCacheKey(songID: songID, targetLanguage: target, accountID: accountID),
                lyrics: lyrics, usesFakeTranslator: usesFakeTranslator
            ),
            isEnabled: isEnabled, showsTranslations: showsTranslations, server: server,
            isOffline: downloads.accountId == accountID && downloads.isOffline
        )
    }

    var body: some View {
        Color.clear
            .background {
                if let batch {
                    Color.clear
                        .translationTask(
                            TranslationSession.Configuration(
                                source: batch.group.sourceLanguage.map { Locale.Language(identifier: $0) },
                                target: Locale.Language(identifier: batch.plan.targetLanguage)
                            ),
                            action: LyricsTranslationBatch.action(for: batch) { id, translations in
                                guard self.batch?.id == id, !Task.isCancelled else { return }
                                await complete(batch, translations: translations)
                            }
                        )
                        .id(batch.id)
                }
            }
            .task(id: Work(request: request, serverRefresh: serverRefresh)) {
                await prepare(request)
                await refreshServerTranslations(request)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
                targetLanguage = LyricsTranslationDetection.targetLanguage()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    #if DEBUG
    /// `-SongbirdDebugTranslationsFile <name>`: what the stand-in translator answers, from a JSON file in the app's Caches
    /// folder (each line's words and their translation), so pictures can show a real translation. The simulator has no
    /// translator of its own, and the words stay out of the repository.
    private static let fileTranslations: [String: String]? = {
        guard let name = UserDefaults.standard.string(forKey: "SongbirdDebugTranslationsFile"),
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
            let data = try? Data(contentsOf: caches.appending(path: name))
        else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }()
    #endif

    private func prepare(_ request: Request) async {
        let revision = UUID()
        self.revision = revision
        batch = nil
        remainingGroups = []
        batchTranslations = [:]
        serverTranslations = [:]
        batchHadFailure = false
        if currentInput != request.input {
            currentInput = request.input
            supportedInput = nil
            supportedPlan = nil
            onAvailabilityChange(false)
            onTranslationsChange([:])
        }
        if !request.showsTranslations { onTranslationsChange([:]) }
        guard request.isEnabled else {
            onPhaseChange(.idle)
            return
        }
        onPhaseChange(.idle)

        let input = request.input
        let lines = input.lyrics.lines.map(\.text)
        let prepared: LyricsTranslationCache.Preparation
        #if DEBUG
        if input.usesFakeTranslator {
            // Fixture translations must never read or replace real cached translations.
            let plan = await Task.detached(priority: .userInitiated) {
                LyricsTranslationDetection.plan(for: lines, targetLanguage: input.key.targetLanguage)
            }.value
            prepared = LyricsTranslationCache.Preparation(plan: plan, translations: nil)
        } else {
            prepared = await LyricsTranslationCache.shared.preparation(for: input.key, lines: lines)
        }
        #else
        prepared = await LyricsTranslationCache.shared.preparation(for: input.key, lines: lines)
        #endif
        guard !Task.isCancelled, self.revision == revision else { return }
        let plan: LyricsTranslationPlan
        if !prepared.isAvailable {
            plan = LyricsTranslationPlan(targetLanguage: input.key.targetLanguage, lines: [])
        } else if supportedInput == input, let supportedPlan {
            plan = supportedPlan
        } else {
            #if DEBUG
            if input.usesFakeTranslator {
                plan = prepared.plan
            } else {
                plan = await LyricsTranslationBatch.supportedPlan(prepared.plan)
            }
            #else
            plan = await LyricsTranslationBatch.supportedPlan(prepared.plan)
            #endif
            guard !Task.isCancelled, self.revision == revision else { return }
            supportedInput = input
            supportedPlan = plan
        }

        var serverResults = prepared.serverTranslations ?? [:]
        onAvailabilityChange(!serverResults.isEmpty || plan.hasTranslatableLines)
        if !input.usesFakeTranslator, prepared.serverTranslations == nil {
            let load = serverLoad(for: request, lines: lines)
            do {
                serverResults = try await LyricsTranslationCache.shared.serverTranslations(
                    for: input.key, lines: lines, serverVersion: Self.serverBuild(request), load: load
                )
            } catch {
                guard !Task.isCancelled, self.revision == revision else { return }
                LyricsTranslationBatch.logger.info(
                    "Server lyrics translation unavailable: \((error as NSError).domain, privacy: .public) \((error as NSError).code)"
                )
            }
        }
        guard !Task.isCancelled, self.revision == revision else { return }
        serverTranslations = serverResults
        onAvailabilityChange(!serverResults.isEmpty || plan.hasTranslatableLines)
        if !prepared.isAvailable && serverResults.isEmpty {
            onAvailabilityChange(false)
            onTranslationsChange([:])
            onPhaseChange(.done)
            return
        }
        guard request.showsTranslations else { return }
        onTranslationsChange(serverResults)
        let fallback = plan.excluding(serverResults, over: lines)
        guard fallback.hasTranslatableLines else {
            if !serverResults.isEmpty {
                onPhaseChange(.done)
                return
            }
            onPhaseChange(prepared.plan.hasTranslatableLines ? .failed : .done)
            return
        }

        #if DEBUG
        if input.usesFakeTranslator {
            let translations = Dictionary(
                uniqueKeysWithValues: plan.lines.compactMap { line in
                    guard let texts = Self.fileTranslations else { return (line.index, "[EN] " + line.text) }
                    return texts[line.text].map { (line.index, $0) }
                })
            onTranslationsChange(plan.expanding(translations, over: lines))
            onPhaseChange(.done)
            return
        }
        #endif
        if let translations = prepared.translations {
            let translations = fallback.expanding(translations, over: lines)
            if !translations.isEmpty {
                onTranslationsChange(translations.merging(serverResults) { _, server in server })
                onPhaseChange(.done)
                return
            }
        }
        let groups = fallback.groups
        guard let first = groups.first else { return }
        onPhaseChange(.translating)
        remainingGroups = Array(groups.dropFirst())
        batch = LyricsTranslationBatch(key: input.key, sourceLines: lines, plan: fallback, group: first)
    }

    /// What tells one server release from the next: its build where it gives one, since the version stays the same
    /// across releases.
    private static func serverBuild(_ request: Request) -> String? {
        request.server.map { $0.capabilities.build ?? $0.capabilities.serverVersion }
    }

    /// Reads the server's translations for the request's song, or nil with no server to ask.
    private func serverLoad(for request: Request, lines: [String]) -> (@Sendable () async throws -> [Int: String])? {
        guard let server = request.server, !request.isOffline else { return nil }
        let service = AllstarrService(connection: server.connection, capabilities: server.capabilities)
        let key = request.input.key
        return {
            guard let response = try await service.lyricsTranslation(trackId: key.songID, to: key.targetLanguage) else {
                return [:]
            }
            return LyricsTranslationMapping.translations(
                from: response.lines.map { (index: $0.index, source: $0.source, text: $0.text) }, over: lines
            )
        }
    }

    /// After the saved translations are on screen: asks the server again when they are old, and prepares the song
    /// once more if its answer changed.
    private func refreshServerTranslations(_ request: Request) async {
        let input = request.input
        guard request.isEnabled, request.showsTranslations, !input.usesFakeTranslator, !Task.isCancelled else { return }
        let lines = input.lyrics.lines.map(\.text)
        let serverVersion = Self.serverBuild(request)
        guard let load = serverLoad(for: request, lines: lines),
            await LyricsTranslationCache.shared.serverRefreshIsDue(
                for: input.key, lines: lines, serverVersion: serverVersion)
        else { return }
        do {
            let changed = try await LyricsTranslationCache.shared.refreshServerTranslations(
                for: input.key, lines: lines, serverVersion: serverVersion, load: load
            )
            guard changed, !Task.isCancelled, currentInput == input else { return }
            serverRefresh += 1
        } catch {
            guard !Task.isCancelled else { return }
            LyricsTranslationBatch.logger.info(
                "Server lyrics translation refresh failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code)"
            )
        }
    }

    private func complete(_ completed: LyricsTranslationBatch, translations: [Int: String]?) async {
        if let translations {
            batchTranslations.merge(translations) { _, new in new }
        } else {
            batchHadFailure = true
        }
        let expanded = completed.plan.expanding(batchTranslations, over: completed.sourceLines)
        let translations = expanded.merging(serverTranslations) { _, server in server }
        onTranslationsChange(translations)
        if !remainingGroups.isEmpty {
            let next = remainingGroups.removeFirst()
            batch = LyricsTranslationBatch(
                key: completed.key, sourceLines: completed.sourceLines, plan: completed.plan, group: next)
            return
        }
        onPhaseChange(translations.isEmpty && batchHadFailure ? .failed : .done)
        guard !batchHadFailure else { return }
        onAvailabilityChange(!translations.isEmpty)
        do {
            try await LyricsTranslationCache.shared.store(expanded, for: completed.key, lines: completed.sourceLines)
        } catch {
            LyricsTranslationBatch.logger.error(
                "Lyrics translation cache write failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code)"
            )
        }
    }
}

private struct LyricsTranslationBatch: Sendable {
    nonisolated static let logger = Logger(subsystem: "me.joshpatra.songbird", category: "translation")

    let id = UUID()
    let key: LyricsTranslationCacheKey
    let sourceLines: [String]
    let plan: LyricsTranslationPlan
    let group: LyricsTranslationPlan.Group

    nonisolated static func supportedPlan(_ plan: LyricsTranslationPlan) async -> LyricsTranslationPlan {
        let availability = LanguageAvailability()
        let target = Locale.Language(identifier: plan.targetLanguage)
        var supported: [LyricsTranslationPlan.Line] = []
        var languages: [String: Bool] = [:]
        for line in plan.lines {
            guard !Task.isCancelled else { break }
            let isSupported: Bool
            if let source = line.sourceLanguage {
                if let cached = languages[source] {
                    isSupported = cached
                } else {
                    let status = await availability.status(from: Locale.Language(identifier: source), to: target)
                    isSupported = status == .installed || status == .supported
                    languages[source] = isSupported
                }
            } else {
                do {
                    let status = try await availability.status(for: line.text, to: target)
                    isSupported = status == .installed || status == .supported
                } catch {
                    guard !Task.isCancelled else { break }
                    logger.error(
                        "Lyrics translation language check failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code)"
                    )
                    isSupported = false
                }
            }
            if isSupported { supported.append(line) }
        }
        return LyricsTranslationPlan(targetLanguage: plan.targetLanguage, lines: supported)
    }

    // Construct the session's action outside the main actor; only its completed batch returns to the view.
    nonisolated static func action(
        for batch: Self,
        completion: @escaping @MainActor @Sendable (UUID, [Int: String]?) async -> Void
    ) -> (TranslationSession) async -> Void {
        { session in
            do {
                let requests = batch.group.lines.map {
                    TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.index))
                }
                let responses = try await session.translations(from: requests)
                guard !Task.isCancelled else { return }
                let translations = batch.plan.translations(
                    from: responses.map {
                        (clientIdentifier: $0.clientIdentifier, targetText: $0.targetText)
                    })
                await completion(batch.id, translations)
            } catch {
                guard !Task.isCancelled else { return }
                logger.error(
                    "Lyrics translation failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code)"
                )
                await completion(batch.id, nil)
            }
        }
    }
}
