import Foundation
import Observation
import ServerKit
import SongbirdModels

extension ForYouSourceID {
    /// The listener's stats and yearly Recap.
    var supportsStats: Bool { home.isAllstarr == true && capabilities?.supports(.stats) == true }
    /// The listener's taste and sound.
    var supportsTaste: Bool { home.isAllstarr == true && capabilities?.supports(.taste) == true }
    var supportsListening: Bool { supportsStats || supportsTaste }
}

/// One stats answer a page can ask for: a period, or a calendar year for This year and a Recap.
struct ListeningStatsRequest: Hashable, Sendable {
    let period: ListeningPeriod
    let year: Int?

    /// A period; `.year` means this calendar year.
    init(period: ListeningPeriod, now: Date = .now, calendar: Calendar = .current) {
        self.period = period
        year = period == .year ? calendar.component(.year, from: now) : nil
    }

    /// A calendar year's Recap. This year's is the same answer as This year on the stats page.
    init(year: Int) {
        period = .year
        self.year = year
    }

    var cacheKey: String {
        if let year { return "listening.stats.year.\(year)" }
        return "listening.stats.\(period.rawValue)"
    }
}

/// The listening pages.
enum ListeningPage: Hashable, Sendable {
    case stats
    /// A year's Recap; nil opens the year that fits best right now.
    case recap(year: Int?)
    case taste

    var feature: AllstarrCapabilities.Feature {
        switch self {
        case .stats, .recap: .stats
        case .taste: .taste
        }
    }
}

/// A listening page pushed on a browsing stack, tied to the account it was opened for, like the releases page.
struct ListeningDestination: Hashable, Sendable {
    let source: HomeSourceID
    let page: ListeningPage
}

/// What one request came back with.
enum ListeningAnswer<Value: Sendable>: Sendable {
    case value(Value)
    /// The server answered with nothing to show, such as a route it doesn't have yet.
    case unavailable
    case failed
}

// Listening answers are plain values already, so each is its own snapshot.
extension ListeningStats: ResponseCacheable {
    var snapshot: ListeningStats { self }
    init(snapshot: ListeningStats) { self = snapshot }
}

extension ListeningTaste: ResponseCacheable {
    var snapshot: ListeningTaste { self }
    init(snapshot: ListeningTaste) { self = snapshot }
}

extension ListeningSound: ResponseCacheable {
    var snapshot: ListeningSound { self }
    init(snapshot: ListeningSound) { self = snapshot }
}

/// Loads the listener's stats, taste and sound for the listening pages. Each page keeps its own; answers
/// also go to the response cache, so coming back to a page shows its last numbers at once while it asks again.
@MainActor
@Observable
final class ListeningModel {
    private(set) var source: ForYouSourceID?
    private(set) var stats: [ListeningStatsRequest: ListeningStats] = [:]
    private(set) var loadingStats: Set<ListeningStatsRequest> = []
    private(set) var failedStats: Set<ListeningStatsRequest> = []
    private(set) var unavailableStats: Set<ListeningStatsRequest> = []
    private(set) var taste: ListeningTaste?
    private(set) var sound: ListeningSound?
    private(set) var isLoadingTaste = false
    private(set) var tasteFailed = false
    private(set) var tasteUnavailable = false
    private(set) var soundFailed = false

    private var listening: AllstarrListening?
    private var restoredKeys: Set<String> = []
    /// The latest load of each request, so an older one finishing late can't clear a newer one's loading state.
    private var statsLoads: [ListeningStatsRequest: UUID] = [:]
    /// The read of each request that is on its way. It belongs to the model, not to the page's own task, so moving
    /// to another period or leaving the page doesn't drop it: a year's stats can take seconds to build on the server,
    /// and a dropped request made the server throw the work away, so every return to the period started it again
    /// (server logs: four reads dropped after 1 to 3 s, none answered).
    private var statsReads: [ListeningStatsRequest: Task<ListeningAnswer<ListeningStats>, Never>] = [:]
    private var tasteLoad: UUID?

    /// Points the model at an account; another account's answers are dropped.
    func use(connection: JellyfinConnection?, source: ForYouSourceID) {
        guard self.source != source else { return }
        if self.source?.home.accountID != source.home.accountID {
            stats = [:]
            taste = nil
            sound = nil
            restoredKeys = []
        }
        self.source = source
        listening = connection.flatMap {
            $0.isAllstarr ? AllstarrListening(connection: $0, capabilities: source.capabilities) : nil
        }
        statsReads.values.forEach { $0.cancel() }
        statsReads = [:]
        statsLoads = [:]
        tasteLoad = nil
        loadingStats = []
        failedStats = []
        unavailableStats = []
        isLoadingTaste = false
        tasteFailed = false
        tasteUnavailable = false
        soundFailed = false
    }

    /// Shows the saved answer for `request` at once, then asks allstarr again.
    func loadStats(_ request: ListeningStatsRequest) async {
        guard let source, source.supportsStats, !Task.isCancelled else { return }
        await restore(request, source: source)
        guard self.source == source, !Task.isCancelled else { return }
        guard let listening else {
            if stats[request] == nil { failedStats.insert(request) }
            return
        }
        let load = UUID()
        statsLoads[request] = load
        loadingStats.insert(request)
        failedStats.remove(request)
        unavailableStats.remove(request)
        let read =
            statsReads[request]
            ?? Task {
                await Self.answer { try await listening.stats(request.period, year: request.year) }
            }
        statsReads[request] = read
        let answer = await read.value
        guard self.source == source else { return }
        if statsReads[request] == read { statsReads[request] = nil }
        guard statsLoads[request] == load else { return }
        statsLoads[request] = nil
        loadingStats.remove(request)
        switch answer {
        case .value(let value):
            // Kept even when the listener has moved to another period: it is there when they come back.
            if stats[request] != value { stats[request] = value }
            await ScreenResponseCache.save(value, accountID: source.home.accountID, key: request.cacheKey)
        case .unavailable:
            // A page that went away, or a period the listener moved off, keeps what it had.
            if !Task.isCancelled { unavailableStats.insert(request) }
        case .failed:
            if !Task.isCancelled { failedStats.insert(request) }
        }
    }

    /// A year and the one before it, which the Recap compares against.
    func loadRecap(year: Int) async {
        async let current: Void = loadStats(ListeningStatsRequest(year: year))
        async let previous: Void = loadStats(ListeningStatsRequest(year: year - 1))
        await current
        await previous
    }

    /// Taste and sound together, since one page shows both.
    func loadTaste() async {
        guard let source, source.supportsTaste, !Task.isCancelled else { return }
        await restoreTaste(source: source)
        guard self.source == source, !Task.isCancelled else { return }
        guard let listening else {
            let hasNoCache = taste == nil && sound == nil
            tasteFailed = hasNoCache
            soundFailed = hasNoCache
            return
        }
        let load = UUID()
        tasteLoad = load
        isLoadingTaste = true
        tasteFailed = false
        tasteUnavailable = false
        soundFailed = false
        async let tasteAnswer = Self.answer { try await listening.taste() }
        async let soundAnswer = Self.answer { try await listening.sound() }
        let (newTaste, newSound) = await (tasteAnswer, soundAnswer)
        guard self.source == source, tasteLoad == load else { return }
        tasteLoad = nil
        isLoadingTaste = false
        guard !Task.isCancelled else { return }
        let accountID = source.home.accountID
        switch newTaste {
        case .value(let value):
            if taste != value { taste = value }
            await ScreenResponseCache.save(value, accountID: accountID, key: Self.tasteKey)
        case .unavailable:
            tasteUnavailable = true
        case .failed:
            tasteFailed = true
        }
        switch newSound {
        case .value(let value):
            if sound != value { sound = value }
            await ScreenResponseCache.save(value, accountID: accountID, key: Self.soundKey)
        case .unavailable:
            break
        case .failed:
            soundFailed = true
        }
    }

    private static let tasteKey = "listening.taste"
    private static let soundKey = "listening.sound"

    private func restore(_ request: ListeningStatsRequest, source: ForYouSourceID) async {
        guard stats[request] == nil, restoredKeys.insert(request.cacheKey).inserted,
            let cached = await ScreenResponseCache.load(
                ListeningStats.self, accountID: source.home.accountID, key: request.cacheKey
            ),
            self.source == source, stats[request] == nil
        else { return }
        stats[request] = cached
    }

    private func restoreTaste(source: ForYouSourceID) async {
        let accountID = source.home.accountID
        if taste == nil, restoredKeys.insert(Self.tasteKey).inserted,
            let cached = await ScreenResponseCache.load(ListeningTaste.self, accountID: accountID, key: Self.tasteKey),
            self.source == source, taste == nil
        {
            taste = cached
        }
        if sound == nil, restoredKeys.insert(Self.soundKey).inserted,
            let cached = await ScreenResponseCache.load(ListeningSound.self, accountID: accountID, key: Self.soundKey),
            self.source == source, sound == nil
        {
            sound = cached
        }
    }

    private nonisolated static func answer<Value: Sendable>(
        _ read: @Sendable () async throws -> Value?
    ) async -> ListeningAnswer<Value> {
        do {
            guard let value = try await read() else { return .unavailable }
            return .value(value)
        } catch {
            return .failed
        }
    }
}
