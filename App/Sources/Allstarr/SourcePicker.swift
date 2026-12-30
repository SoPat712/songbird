import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The places a song can play from, for the list at the player's logo and the song menu, and what becomes of a pick.
@MainActor
@Observable
final class SourcePicker {
    static let shared = SourcePicker()

    struct Offer {
        fileprivate(set) var match: AllstarrMatch?
        /// The question on its way to the server.
        fileprivate var request: UUID?
        fileprivate(set) var hasFailed = false

        var choices: PlayFromChoices? { match.map(PlayFromChoices.init) }
        var isLoading: Bool { request != nil }
    }

    /// What a pick is made with; a list and a menu have it in their surroundings.
    @MainActor
    struct Context {
        let accounts: AccountManager
        let player: PlayerController
        let factsStore: ItemFactsStore?

        fileprivate var source: ItemFactsConnectionID {
            ItemFactsConnectionID(
                accountId: accounts.currentAccountId, connection: accounts.currentConnection,
                capabilities: accounts.currentCapabilities)
        }

        fileprivate var service: AllstarrService? {
            accounts.currentConnection.map {
                AllstarrService(connection: $0, capabilities: accounts.currentCapabilities)
            }
        }
    }

    private(set) var offers: [String: Offer] = [:]
    /// The song whose pick is on its way to the server.
    private(set) var saving: String?
    /// The services' marks for the song menu, whose rows can only show pictures.
    private(set) var menuMarks: [String: UIImage] = [:]
    @ObservationIgnored private var source: ItemFactsConnectionID?
    @ObservationIgnored private var pick: Task<Void, Never>?
    @ObservationIgnored private var lastSave: Task<Void, any Error>?

    /// Whether the listener can choose where the song plays from. A song of their own plays from its file.
    static func isOffered(for itemId: String, factsStore: ItemFactsStore?, accounts: AccountManager?) -> Bool {
        guard let accounts, !OfflinePages.isOffline(accounts: accounts) else { return false }
        return AllstarrPresentation.supports(
            .fixesMatch, isAllstarr: accounts.currentMusicConnection?.isAllstarr == true,
            capabilities: accounts.currentCapabilities)
            && AllstarrPresentation.canRematch(
                itemId: itemId, facts: factsStore?.facts(for: itemId), playback: factsStore?.playback(for: itemId))
    }

    // MARK: The list

    /// Asks the server for the song's places each time a list of them opens: services come and go. The ones it named
    /// before show meanwhile.
    func load(_ itemId: String, in context: Context) {
        forgetOtherAccounts(context)
        guard offers[itemId]?.isLoading != true, let service = context.service else { return }
        let request = UUID()
        offers[itemId, default: Offer()].request = request
        offers[itemId]?.hasFailed = false
        Task {
            let match = try? await service.match(itemId: itemId)
            // A pick made meanwhile knows better.
            guard offers[itemId]?.request == request else { return }
            offers[itemId]?.request = nil
            guard let match else {
                offers[itemId]?.hasFailed = offers[itemId]?.match == nil
                return
            }
            offers[itemId]?.match = match
            await loadMarks(PlayFromChoices(match).places.map(\.provider), in: context)
        }
    }

    private func forgetOtherAccounts(_ context: Context) {
        guard source != context.source else { return }
        source = context.source
        offers = [:]
        menuMarks = [:]
        saving = nil
        pick?.cancel()
    }

    // MARK: A pick

    /// Plays the song from the chosen place. The one that is playing goes over to it within the same play; another
    /// starts now, if `startsSong`, and the queue stays.
    func choose(_ choice: PlayFromChoice, for track: PlayableTrack, startsSong: Bool, in context: Context) {
        guard let service = context.service, let choices = offers[track.id]?.choices else { return }
        let id = track.id
        let player = context.player
        let source = context.source
        pick?.cancel()
        saving = id
        // A task of its own, so nothing that ends the pick stops it: the choice was made.
        let save = save(choice, from: choices, for: id, service: service)
        pick = Task {
            do {
                try await save.value
            } catch {
                guard !Task.isCancelled else { return }
                saving = nil
                QueueConfirmation.show(
                    String(localized: "Your choice wasn't saved. Try again."), systemImage: "exclamationmark.triangle",
                    seconds: 3)
                return
            }
            guard !Task.isCancelled, self.source == source else { return }
            saving = nil
            // The answer to a pick can name a service the list didn't have before.
            if let places = offers[id]?.choices?.places {
                Task { await loadMarks(places.map(\.provider), in: context) }
            }
            let earlier = AllstarrPlaybackRequests.latest(for: id)
            guard player.currentTrack?.id == id else {
                context.factsStore?.forgetOrigin(of: id)
                if startsSong { player.playFromChosenSource(track) } else { player.recordingChanged(forTrackID: id) }
                Task { await context.factsStore?.refresh([id]) }
                if startsSong { await follow(choice, of: id, after: earlier, service: service, player: player) }
                return
            }
            if !plays(from: choice, itemId: id, in: context) {
                context.factsStore?.forgetOrigin(of: id)
                player.sourceChosen(forTrackID: id)
                Task { await context.factsStore?.refresh([id]) }
            }
            if startsSong, !player.isPlaying { player.resume() }
            await follow(choice, of: id, after: earlier, service: service, player: player)
        }
    }

    /// Whether the playing song comes from the chosen service already, and isn't on its way to another. What the server
    /// would pick can be another one than was chosen before, so leaving it to the server always asks anew.
    private func plays(from choice: PlayFromChoice, itemId: String, in context: Context) -> Bool {
        guard !context.player.isChangingSource, let store = context.factsStore,
            let place = offers[itemId]?.choices?.place(of: choice)
        else { return false }
        let now = store.source(
            for: store.facts(for: itemId), playback: store.playback(for: itemId), itemId: itemId)
        guard !now.isDeliveryUnknown, let provider = now.provider else { return false }
        return PlayFromChoices.service(provider.id) == PlayFromChoices.service(place.provider.id)
    }

    /// Saves one pick after the other: overtaken by an earlier one, the later pick would be lost.
    private func save(
        _ choice: PlayFromChoice, from choices: PlayFromChoices, for itemId: String, service: AllstarrService
    ) -> Task<Void, any Error> {
        let earlier = lastSave
        let source = source
        let task = Task {
            _ = await earlier?.result
            guard self.source == source, let match = offers[itemId]?.match else { throw CancellationError() }
            let saved: AllstarrMatch
            do {
                saved = try await send(choice, from: choices, for: itemId, to: match, service: service)
            } catch AllstarrServiceError.conflict {
                // The list has changed on the server since it was read. The same place is picked from the new one.
                guard let latest = try await service.match(itemId: itemId) else {
                    throw AllstarrServiceError.unavailable
                }
                saved = try await send(choice, from: choices, for: itemId, to: latest, service: service)
            }
            guard self.source == source else { return }
            offers[itemId]?.match = saved
            offers[itemId]?.request = nil
        }
        lastSave = task
        return task
    }

    private func send(
        _ choice: PlayFromChoice, from choices: PlayFromChoices, for itemId: String, to match: AllstarrMatch,
        service: AllstarrService
    ) async throws -> AllstarrMatch {
        let current = PlayFromChoices(match)
        guard let choice = current.same(as: choice, from: choices) else { throw AllstarrServiceError.unavailable }
        guard choice != current.chosen else { return match }
        let saved: AllstarrMatch? =
            switch choice {
            case .automatic: try await service.clearMatch(itemId: itemId, revision: match.revision)
            case .candidate(let id):
                try await service.setMatch(itemId: itemId, candidateId: id, revision: match.revision)
            }
        guard let saved else { throw AllstarrServiceError.unavailable }
        return saved
    }

    /// Waits until the server knows who delivers the song, and says so if it isn't the service that was chosen: the
    /// server goes on to the next one that can play it, and the pick seemed to do nothing.
    private func follow(
        _ choice: PlayFromChoice, of itemId: String, after earlier: String?, service: AllstarrService,
        player: PlayerController
    ) async {
        guard let wanted = offers[itemId]?.choices?.place(of: choice)?.provider else { return }
        for _ in 0..<60 {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard player.currentTrack?.id == itemId else { return }
            guard let request = AllstarrPlaybackRequests.latest(for: itemId), request != earlier else { continue }
            guard let attempts = try? await service.playbackAttempts(requestId: request), attempts.isSettled else {
                continue
            }
            guard !Task.isCancelled, let notice = SourcePickNotice.text(wanted: wanted, attempts: attempts) else {
                return
            }
            QueueConfirmation.show(notice, systemImage: "exclamationmark.triangle", seconds: 4)
            return
        }
    }

    // MARK: Marks for the menu

    private func loadMarks(_ providers: [AllstarrProvider], in context: Context) async {
        guard let store = context.factsStore else { return }
        for provider in providers where menuMarks[provider.id] == nil {
            for isGlyph in [true, false] {
                guard let key = store.providerIconCacheKey(provider, glyph: isGlyph, pixelSize: MenuMark.pixelSize),
                    let image = await SongProviderIconCache.shared.image(
                        for: key, glyph: isGlyph, pixelSize: MenuMark.pixelSize,
                        load: { await store.providerIcon(provider, glyph: isGlyph, pixelSize: MenuMark.pixelSize) })
                else { continue }
                menuMarks[provider.id] = MenuMark.image(image, isGlyph: isGlyph)
                break
            }
        }
    }
}

/// A service's logo at the size of a menu's symbols: a menu shows a picture at the size it has.
@MainActor
private enum MenuMark {
    private static let side: CGFloat = 22
    static let pixelSize = Int(side * 3)

    static func image(_ logo: UIImage, isGlyph: Bool) -> UIImage {
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let scale = min(side / logo.size.width, side / logo.size.height)
        let size = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
        let drawn = UIGraphicsImageRenderer(bounds: bounds).image { _ in
            if !isGlyph { UIBezierPath(roundedRect: bounds, cornerRadius: side * 0.225).addClip() }
            logo.draw(
                in: CGRect(
                    x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        return drawn.withRenderingMode(isGlyph ? .alwaysTemplate : .alwaysOriginal)
    }
}
