import CarPlay
import CarPlayContent
import MediaPlayer
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import UIKit

/// Taps on the car's star that are still saving.
@MainActor
@Observable
private final class CarPlayFavorites {
    var pending: [String: Bool] = [:]
}

/// Now Playing. The cover, scrubber and transport are the
/// system's, drawn from the lock screen's Now Playing info and remote commands; Songbird adds Shuffle, Repeat
/// and Saved, and the Up Next list. The buttons follow the player and are replaced only when they change.
@MainActor
final class CarPlayNowPlayingController: NSObject, CPNowPlayingTemplateObserver {
    private struct Buttons: Equatable {
        let hasTrack: Bool
        let isShuffled: Bool
        let repeatMode: RepeatMode
        /// Nil disables Saved: no song, or nobody knows yet.
        let isFavorite: Bool?
    }

    /// What the star is looked up for. Not the song alone: one that was playing before the server was found, or
    /// before the car left a dead zone, was never asked about and kept an empty star.
    private struct Playing: Equatable {
        let songID: String?
        let source: LibrarySourceID
        let isOffline: Bool
    }

    private weak var context: CarPlayContext?
    private let favorites = CarPlayFavorites()
    private var buttonsObservation: CarPlayObservation<Buttons>?
    private var trackObservation: CarPlayObservation<Playing?>?
    private var detailTask: Task<Void, Never>?
    private var upNextTapped: ContinuousClock.Instant?
    private var commandTargets: [(command: MPRemoteCommand, target: Any)] = []
    /// The one that turned the shuffle and repeat commands on last. A new car screen can open before the old one
    /// closes, and the old one must not turn off what the new one uses.
    private static weak var commandsOwner: CarPlayNowPlayingController?

    init(context: CarPlayContext) {
        self.context = context
        super.init()
    }

    func start() {
        guard let context else { return }
        let template = CPNowPlayingTemplate.shared
        template.isUpNextButtonEnabled = true
        template.upNextTitle = String(localized: "Up Next")
        template.add(self)
        bindRemoteModes(player: context.player)
        let player = context.player
        trackObservation = CarPlayObservation({ [weak context] in
            context.map {
                Playing(songID: player.currentTrack?.id, source: $0.source, isOffline: $0.isOffline)
            }
        }) { [weak self] _ in
            self?.loadFavorite()
        }
        buttonsObservation = CarPlayObservation({ [unowned self] in self.buttons() }) { [weak self] buttons in
            self?.apply(buttons)
        }
    }

    func stop() {
        CPNowPlayingTemplate.shared.remove(self)
        buttonsObservation?.cancel()
        trackObservation?.cancel()
        detailTask?.cancel()
        for (command, target) in commandTargets {
            command.removeTarget(target)
            if Self.commandsOwner === self { command.isEnabled = false }
        }
        commandTargets = []
    }

    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        MainActor.assumeIsolated {
            // A second tap before the page is up would put another one on top of it.
            let now = ContinuousClock.now
            guard let context, upNextTapped.map({ now - $0 > .seconds(1) }) ?? true else { return }
            upNextTapped = now
            let page = CarPlayUpNextPage(context: context)
            context.pushOverNowPlaying(page.list.template, owner: page)
        }
    }

    private func buttons() -> Buttons {
        guard let context else { return Buttons(hasTrack: false, isShuffled: false, repeatMode: .off, isFavorite: nil) }
        let queue = context.player.queue
        return Buttons(
            hasTrack: context.player.currentTrack != nil, isShuffled: queue.isShuffled,
            repeatMode: queue.repeatMode, isFavorite: isFavorite
        )
    }

    /// The phone's rule (Now Playing's star): a save in progress, then the shared song facts, then what was asked or
    /// said since. With no server the star still works where the song's state is known: the save is kept and sent
    /// later (`SongFavorites`), as on the phone. Not knowing it, the star waits instead of guessing: a favorite whose
    /// lookup had failed showed an empty star, and tapping it changed nothing.
    private var isFavorite: Bool? {
        guard let context, let track = context.player.currentTrack else { return nil }
        if let pending = favorites.pending[track.id] { return pending }
        return context.runtime.itemFacts?.isFavorite(for: track.id)
            ?? SongFavoriteMemory.shared.songs(of: context.accounts.currentAccountId)[track.id]
    }

    private func apply(_ buttons: Buttons) {
        // CarPlay draws its own Shuffle and Repeat buttons from the modes the app reports here.
        let center = MPRemoteCommandCenter.shared()
        center.changeShuffleModeCommand.currentShuffleType = buttons.isShuffled ? .items : .off
        center.changeRepeatModeCommand.currentRepeatType =
            switch buttons.repeatMode {
            case .off: .off
            case .all: .all
            case .one: .one
            }
        let shuffle = CPNowPlayingShuffleButton { [weak self] _ in self?.toggleShuffle() }
        let repeatButton = CPNowPlayingRepeatButton { [weak self] _ in self?.cycleRepeat() }
        shuffle.isEnabled = buttons.hasTrack
        repeatButton.isEnabled = buttons.hasTrack
        let heart = UIImage(systemName: buttons.isFavorite == true ? "star.fill" : "star") ?? UIImage()
        let saved = CPNowPlayingImageButton(image: heart) { [weak self] _ in self?.toggleFavorite() }
        saved.isEnabled = buttons.isFavorite != nil
        // The order: Shuffle, Repeat, Saved. Up Next is CarPlay's own button at the top.
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([shuffle, repeatButton, saved])
    }

    private func toggleShuffle() {
        guard let player = context?.player, player.currentTrack != nil else { return }
        player.setShuffle(!player.queue.isShuffled)
    }

    /// Off, all, one, as the phone's Up next cycles it.
    private func cycleRepeat() {
        guard let player = context?.player, player.currentTrack != nil else { return }
        let next: RepeatMode =
            switch player.queue.repeatMode {
            case .off: .all
            case .all: .one
            case .one: .off
            }
        player.setRepeat(next)
    }

    private func toggleFavorite() {
        guard let context, let track = context.player.currentTrack, favorites.pending[track.id] == nil,
            let current = isFavorite, let accountID = context.accounts.currentAccountId
        else { return }
        let favorite = !current
        favorites.pending[track.id] = favorite
        let source = LibrarySourceID(accountID: accountID, musicConnection: context.connection)
        let accounts = context.accounts
        let factsStore = context.runtime.itemFacts
        Task { [weak self] in
            do {
                try await SongFavorites.setFavorite(
                    favorite, for: track, source: source, accounts: accounts, factsStore: factsStore
                )
            } catch {
                if !(error is CancellationError) {
                    self?.context?.showFailure(String(localized: "Couldn't save favorite"))
                }
            }
            self?.favorites.pending[track.id] = nil
        }
    }

    /// Asks the server whether a new song is saved, unless the phone's facts already know.
    private func loadFavorite() {
        detailTask?.cancel()
        // Offline mode asks the server nothing; the star waits on what the phone already knows.
        guard let context, !context.isOffline, let track = context.player.currentTrack, let library = context.library
        else { return }
        let source = context.source
        let id = track.id
        guard let accountID = source.accountID, isFavorite == nil else { return }
        detailTask = Task { [weak self] in
            // Asked again after a miss: one weak spot at a song's start left it without a star to its end.
            for wait in [0, 3, 10, 30, 60] {
                if wait > 0 {
                    do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                }
                guard let detail = try? await library.songDetail(id: id) else { continue }
                guard let self, !Task.isCancelled, self.context?.source == source else { return }
                // Set from the Watch or by Siri while the server was asked: that is the newer answer.
                guard self.isFavorite == nil else { return }
                SongFavoriteMemory.shared.note(detail.song.isFavorite, songID: id, accountID: accountID)
                return
            }
        }
    }

    /// The car's own shuffle and repeat controls change the player's modes while CarPlay is connected.
    private func bindRemoteModes(player: PlayerController) {
        let center = MPRemoteCommandCenter.shared()
        let shuffle = center.changeShuffleModeCommand.addTarget { @Sendable [weak player] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let on = event.shuffleType != .off
            Task { @MainActor in player?.setShuffle(on) }
            return .success
        }
        let repeats = center.changeRepeatModeCommand.addTarget { @Sendable [weak player] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: RepeatMode =
                switch event.repeatType {
                case .one: .one
                case .all: .all
                default: .off
                }
            Task { @MainActor in player?.setRepeat(mode) }
            return .success
        }
        Self.commandsOwner = self
        center.changeShuffleModeCommand.isEnabled = true
        center.changeRepeatModeCommand.isEnabled = true
        commandTargets = [(center.changeShuffleModeCommand, shuffle), (center.changeRepeatModeCommand, repeats)]
    }
}

/// Up Next: the queue after the current song, in the phone's sections. Tapping a song plays it and returns to
/// Now Playing. It follows the queue while it's open.
@MainActor
final class CarPlayUpNextPage {
    let list: CarPlayList
    private var observation: CarPlayObservation<[CarPlayUpNextSection]>?

    init(context: CarPlayContext) {
        list = CarPlayList(title: String(localized: "Up Next"), context: context)
        let player = context.player
        let maximumItemCount = context.maximumItemCount
        let maximumSectionCount = context.maximumSectionCount
        observation = CarPlayObservation({
            CarPlayUpNext.sections(
                player.queue, maximumItemCount: maximumItemCount, maximumSectionCount: maximumSectionCount)
        }) { [weak self, weak context] sections in
            guard let self, let context else { return }
            self.render(sections, context: context)
        }
    }

    private func render(_ sections: [CarPlayUpNextSection], context: CarPlayContext) {
        list.show(
            sections.map { section in
                CarPlayListSection(
                    header: Self.header(section.kind).carPlayHeader,
                    rows: section.entries.map { entry in
                        context.row(
                            MediaTitleFormatting.song(entry.track.title),
                            detail: MediaTitleFormatting.artist(entry.track.artist),
                            image: .artwork([entry.track.artworkURL].compactMap { $0 })
                        ) { [weak context] done in
                            context?.player.jump(to: entry.id)
                            context?.showNowPlaying()
                            done()
                        }
                    })
            },
            ifEmpty: CarPlayMessage(
                String(localized: "Nothing up next"),
                subtitle: String(localized: "Songs you add, and the rest of the album or playlist, appear here.")
            ))
    }

    private static func header(_ kind: CarPlayUpNextSection.Kind) -> String {
        switch kind {
        case .playingNext: String(localized: "Playing Next")
        case .continuePlaying: String(localized: "Continue Playing")
        case .autoplay: String(localized: "Autoplay")
        }
    }
}
