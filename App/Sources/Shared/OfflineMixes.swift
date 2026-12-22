import Foundation
import ServerKit
import SongbirdModels

/// Reads each of For You's mixes once while the server answers, so that offline a mix opens with its songs and is
/// in full color when some of them are on the phone.
///
/// A mix's songs were only known once the listener had opened it, so offline nearly every mix was greyed and
/// opened empty, even with the whole library downloaded. After For You has loaded, on a connection that isn't
/// metered, the mixes that changed since they were last read are read one at a time: allstarr answers a mix's
/// songs slowly when many are asked at once.
@MainActor
final class OfflineMixes {
    static let shared = OfflineMixes()

    private static let stampsKey = "mix-stamps"

    private var task: Task<Void, Never>?

    /// Saves the songs of the mixes that are due; a pass under way gives way to the new list.
    func keep(
        _ mixes: [ForYouStoredMix], service: AllstarrService, accountID: UUID?, store: SavedPageStore = .shared
    ) {
        task?.cancel()
        guard let accountID else { return }
        task = Task {
            var stamps = await store.page([String: String].self, accountID: accountID, key: Self.stampsKey).value ?? [:]
            let due = MixStamps.due(mixes, stamps: stamps)
            guard !due.isEmpty else { return }
            // At a quiet moment after the page has loaded, and not over a connection the listener pays for by use.
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, !DataSaver.isOn, await !OfflineLists.isMetered() else { return }
            for mix in due {
                // A server that stopped answering is asked again at the next look.
                guard !Task.isCancelled, !OfflinePages.isOffline(accountID: accountID),
                    let tracks = try? await service.mixItems(mixId: mix.id), !Task.isCancelled
                else { return }
                await SavedMixes.keep(
                    Mix(
                        id: mix.id, title: mix.summary.name, reason: mix.summary.description, tracks: tracks,
                        coverURLs: [mix.coverURL].compactMap { $0 }
                    ),
                    accountID: accountID, store: store
                )
                stamps[mix.id] = MixStamps.stamp(mix)
                try? await store.save(stamps, accountID: accountID, key: Self.stampsKey)
            }
        }
    }
}
