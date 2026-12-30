import CarPlay
import CarPlayContent
import ServerKit
import SongbirdModels
import UIKit

/// For You (allstarr only): the phone tab's daily mixes, Made for you and New releases as rows of covers, from its own
/// model and snapshots. The tab exists only while the account offers mixes or releases.
@MainActor
final class CarPlayForYouTab: CarPlayTabContent {
    private struct Display: Equatable {
        var mixes: [ForYouStoredMix]
        var releases: [AllstarrRelease]
        var showsMixes: Bool
        var showsReleases: Bool
        var isLoading: Bool
        var failed: Bool
    }

    private let list: CarPlayList
    private weak var context: CarPlayContext?
    private let model = ForYouModel()
    private var state: CarPlayTabState?
    private var observation: CarPlayObservation<Display>?
    private var loadTask: Task<Void, Never>?
    private lazy var retry = CarPlayRetry { [weak self] in await self?.model.refresh() }

    var template: CPListTemplate { list.template }

    init(context: CarPlayContext) {
        self.context = context
        list = CarPlayList(title: String(localized: "For You"), context: context)
        list.template.tabTitle = String(localized: "For You")
        list.template.tabImage = UIImage(systemName: "sparkles")
    }

    func update(_ state: CarPlayTabState) {
        guard state != self.state else { return }
        self.state = state
        observation?.cancel()
        loadTask?.cancel()
        retry.stop()
        model.cancelActions()
        guard !state.account.isOffline else {
            list.showEmpty(.offline)
            return
        }
        load()
        let model = model
        observation = CarPlayObservation({
            Display(
                mixes: model.mixes, releases: model.releases,
                showsMixes: model.source?.supportsMixes == true, showsReleases: model.source?.supportsReleases == true,
                isLoading: model.isLoading, failed: model.mixesFailed || model.releasesFailed
            )
        }) { [weak self] display in
            self?.render(display)
        }
    }

    func didSelect() {
        guard state?.account.isOffline == false else { return }
        Task { [model] in await model.refresh() }
    }

    private func load() {
        guard let context, context.accounts.currentServerKind == .allstarr else { return }
        let accounts = context.accounts
        let source = Self.source(accounts)
        let connection = accounts.currentMusicConnection?.jellyfin
        loadTask = Task { [model] in
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled, Self.source(accounts) == source else { return }
            await model.load(
                connection: connection, source: source,
                isCurrentSource: { Self.source(accounts) == source }
            )
        }
    }

    private static func source(_ accounts: AccountManager) -> ForYouSourceID {
        ForYouSourceID(
            accountID: accounts.currentAccountId, connection: accounts.currentMusicConnection?.jellyfin,
            capabilities: accounts.currentAllstarrCapabilities
        )
    }

    private func render(_ display: Display) {
        guard let context else { return }
        guard display.showsMixes || display.showsReleases || display.isLoading else {
            return list.showMessage(
                String(localized: "For You isn't available"),
                subtitle: String(localized: "Your server doesn't offer personal mixes or followed releases.")
            )
        }
        let daily = display.showsMixes ? display.mixes.filter(\.isDaily) : []
        let releases = display.showsReleases ? display.releases : []
        // The phone's Made for you order: the freshest ready mixes first, locked ones last.
        let personal =
            display.showsMixes
            ? MixPresentation.madeForYou(
                display.mixes.filter { !$0.isDaily }, showsNewReleases: !releases.isEmpty
            ) { $0.summary }
            : []
        if daily.isEmpty, personal.isEmpty, releases.isEmpty {
            if display.isLoading {
                if !retry.isNeeded { list.showEmpty(.loading) }
                return
            }
            if display.failed {
                if context.accountProblem == nil { retry.start() } else { retry.stop() }
                return list.showEmpty(.failed)
            }
            retry.stop()
            return list.showMessage(
                String(localized: "More music, made for you"),
                subtitle: String(localized: "Your personal mixes will appear as you listen.")
            )
        }
        retry.stop()
        let version: AnyHashable = [AnyHashable(daily), AnyHashable(personal), AnyHashable(releases)]
        guard !list.isShowing(version) else { return }
        var shelves: [CarPlayRow] = []
        if !daily.isEmpty {
            shelves.append(
                context.shelf(String(localized: "Your daily mixes"), daily) { [weak self] _, mix in
                    self?.entry(for: mix, detail: mix.subtitle) ?? CarPlayEntry(title: mix.summary.name) { $0() }
                })
        }
        if !personal.isEmpty {
            shelves.append(
                context.shelf(String(localized: "Made for you"), personal) { [weak self] _, mix in
                    self?.entry(for: mix, detail: mix.tileSubtitle) ?? CarPlayEntry(title: mix.summary.name) { $0() }
                })
        }
        if !releases.isEmpty {
            shelves.append(
                context.shelf(String(localized: "New releases"), releases) { context, release in
                    CarPlayEntry(
                        title: MediaTitleFormatting.album(release.title),
                        detail: MediaTitleFormatting.artist(release.artist.name),
                        image: .artwork([release.coverURL].compactMap { $0 }),
                        key: .collection(.album, release.albumId), opens: true
                    ) { [weak context] done in
                        guard let context else { return done() }
                        context.openAlbum(id: release.albumId, title: release.title, then: done)
                    }
                })
        }
        list.show([CarPlayListSection(rows: shelves)], version: version, ifEmpty: CarPlayMessage(.loading))
    }

    /// A stored mix; one still being made shows why and can't be opened yet.
    private func entry(for mix: ForYouStoredMix, detail: String) -> CarPlayEntry {
        CarPlayEntry(
            title: mix.summary.name, detail: detail, image: .mix(mix.summary),
            key: .collection(.mix, mix.id), opens: true, isEnabled: mix.isReady
        ) { [weak self] done in
            guard let self else { return done() }
            self.open(mix, then: done)
        }
    }

    private func open(_ mix: ForYouStoredMix, then done: @escaping () -> Void) {
        guard let opening = context?.startOpening() else { return done() }
        Task {
            do {
                let opened = try await model.openMix(mix)
                guard let opened, let context, context.isStillWanted(opening) else { return done() }
                context.openMix(opened, then: done)
            } catch {
                done()
                guard !(error is CancellationError), let context, context.isStillWanted(opening) else { return }
                context.showFailure(
                    error is ForYouMixError
                        ? String(localized: "There aren't any playable songs in this mix yet. Try again later.")
                        : String(localized: "Couldn't open this mix. Try again."))
            }
        }
    }
}
