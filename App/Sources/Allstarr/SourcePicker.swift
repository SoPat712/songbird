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

        fileprivate var moment: SourcePicks.Moment {
            SourcePicks.Moment(
                accountId: accounts.currentAccountId, songId: player.currentTrack?.id,
                entryId: player.queue.current?.id, isPlaying: player.isPlaying)
        }
    }

    /// The playing song before it was to go over to another source, and where it came from then.
    private struct Origin {
        let songId: String
        let entryId: UUID?
        let provider: AllstarrProvider?
        /// How often a source had been given up for it by then.
        let timesGivenUp: Int
    }

    private(set) var offers: [String: PlayFromOffer] = [:]
    /// The song whose pick is on its way to the server.
    var saving: String? { picks.saving }
    /// The services' marks for the song menu, whose rows can only show pictures.
    private(set) var menuMarks: [String: UIImage] = [:]
    @ObservationIgnored private var source: ItemFactsConnectionID?
    private let picks = SourcePicks()
    @ObservationIgnored private var lastSave: Task<Void, any Error>?
    @ObservationIgnored private var origin: Origin?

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
    /// before show meanwhile. `isRetry` is a listener who asks once more.
    func load(_ itemId: String, isRetry: Bool = false, in context: Context) {
        forgetOldOffers(context)
        guard let service = context.service, (offers[itemId] ?? PlayFromOffer()).canAsk(isRetry: isRetry) else {
            return
        }
        let request = UUID()
        offers[itemId, default: PlayFromOffer()].ask(request)
        Task {
            do {
                let match = try await service.match(itemId: itemId)
                // A pick made meanwhile knows better.
                guard offers[itemId]?.request == request else { return }
                offers[itemId]?.answer(match)
            } catch {
                guard offers[itemId]?.request == request else { return }
                offers[itemId]?.fail()
            }
            guard let places = offers[itemId]?.choices?.places else { return }
            await loadMarks(places.map(\.provider), in: context)
        }
    }

    /// A new address, or a server that has learned something, brings new lists, and a pick goes on through that. Only
    /// another account ends it.
    private func forgetOldOffers(_ context: Context) {
        let now = context.source
        guard source != now else { return }
        if source?.accountId != now.accountId { picks.forget() }
        source = now
        offers = [:]
        menuMarks = [:]
    }

    // MARK: A pick

    /// Plays the song from the chosen place. The one that is playing goes over to it within the same play; another
    /// starts now, if `startsSong`, and the queue stays.
    func choose(_ choice: PlayFromChoice, for track: PlayableTrack, startsSong: Bool, in context: Context) {
        // The connection may have changed since the list was read, but not the account.
        guard source?.accountId == context.source.accountId, let match = offers[track.id]?.match else { return }
        let id = track.id
        let choices = PlayFromChoices(match)
        let wanted = choices.place(of: choice).map { place in
            var provider = place.provider
            provider.name = choices.name(of: place)
            return provider
        }
        let save = save(choice, for: id, from: match, in: context)
        picks.pick(
            for: id, startsSong: startsSong, now: { context.moment },
            save: { try await save.value },
            failed: {
                QueueConfirmation.show(
                    String(localized: "Your choice wasn't saved. Try again."), systemImage: "exclamationmark.triangle",
                    seconds: 3)
            },
            saved: { [self] step in
                // The answer to a pick can name a service the list didn't have before.
                if let places = offers[id]?.choices?.places {
                    Task { await loadMarks(places.map(\.provider), in: context) }
                }
                return take(step, for: track, wanted: wanted, in: context)
            })
    }

    /// What follows once the server has the pick. Returns how to watch the source open, if one does.
    private func take(
        _ step: SourcePicks.Step, for track: PlayableTrack, wanted: AllstarrProvider?, in context: Context
    ) -> (@MainActor () async -> Void)? {
        let id = track.id
        let player = context.player
        if plays(from: wanted, itemId: id, in: context) {
            if step == .changeOver(resumes: true) { player.resume() }
            return nil
        }
        let earlier = AllstarrPlaybackRequests.latest(for: id)
        var before: Origin?
        if case .changeOver = step {
            before = Origin(
                songId: id, entryId: player.queue.current?.id, provider: provider(of: id, in: context),
                timesGivenUp: SourceChanges.timesGivenUp(for: id))
            origin = before
        }
        context.factsStore?.forgetOrigin(of: id)
        switch step {
        case .remember: player.recordingChanged(forTrackID: id)
        case .start: player.playFromChosenSource(track)
        case .changeOver(let resumes):
            player.sourceChosen(forTrackID: id)
            if resumes { player.resume() }
        }
        Task { await context.factsStore?.refresh([id]) }
        guard step != .remember, let wanted else { return nil }
        return { [self] in await follow(wanted, of: id, after: earlier, before: before, in: context) }
    }

    /// Whether the playing song comes from the chosen service already, and isn't on its way to another. What the server
    /// would pick can be another one than was chosen before, so leaving it to the server always asks anew.
    private func plays(from wanted: AllstarrProvider?, itemId: String, in context: Context) -> Bool {
        guard let wanted, context.player.currentTrack?.id == itemId, !context.player.isChangingSource,
            let provider = provider(of: itemId, in: context)
        else { return false }
        return PlayFromChoices.service(provider.id) == PlayFromChoices.service(wanted.id)
    }

    /// The service the playing song is heard from. While another source opens, and after that one was given up, the
    /// server already speaks of the new stream, which nobody hears.
    private func provider(of itemId: String, in context: Context) -> AllstarrProvider? {
        if let origin, origin.songId == itemId, origin.entryId == context.player.queue.current?.id,
            context.player.isChangingSource || SourceChanges.timesGivenUp(for: itemId) != origin.timesGivenUp
        {
            return origin.provider
        }
        guard let store = context.factsStore else { return nil }
        let now = store.source(
            for: store.facts(for: itemId), playback: store.playback(for: itemId), itemId: itemId)
        return now.isDeliveryUnknown ? nil : now.provider
    }

    /// Saves one pick after the other: overtaken by an earlier one, the later pick would be lost.
    private func save(
        _ choice: PlayFromChoice, for itemId: String, from shown: AllstarrMatch, in context: Context
    ) -> Task<Void, any Error> {
        let earlier = lastSave
        let account = context.source.accountId
        let atPick = context.service
        let task = Task {
            _ = await earlier?.result
            let source = context.source
            let isSameAccount = source.accountId == account
            guard let service = (isSameAccount ? context.service : nil) ?? atPick else {
                throw AllstarrServiceError.unavailable
            }
            let choices = PlayFromChoices(shown)
            let match = (isSameAccount ? offers[itemId]?.match : nil) ?? shown
            let saved: AllstarrMatch
            do {
                saved = try await send(choice, from: choices, for: itemId, to: match, service: service)
            } catch {
                // The list has changed on the server since it was read, or the server's address has, as on leaving home.
                // The same place is picked from the new list.
                let now = context.source
                guard now.accountId == account, let service = context.service,
                    error as? AllstarrServiceError == .conflict || now != source,
                    let latest = try await service.match(itemId: itemId)
                else { throw error }
                saved = try await send(choice, from: choices, for: itemId, to: latest, service: service)
            }
            guard context.source.accountId == account else { return }
            offers[itemId]?.answer(saved)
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

    /// Waits until the song has gone over to its new source, or a started one has it, and says so if that isn't the
    /// service that was chosen, or if the song plays on from the old one: the pick seemed to do nothing.
    private func follow(
        _ wanted: AllstarrProvider, of itemId: String, after earlier: String?, before: Origin?, in context: Context
    ) async {
        let account = context.source.accountId
        var tries = 0
        while tries < 60 {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            let now = context.moment
            guard now.songId == itemId, now.accountId == account else { return }
            // Until then what the server says isn't what is heard. The player gives a source up by itself.
            guard !context.player.isChangingSource else { continue }
            tries += 1
            let isGivenUp = before.map { SourceChanges.timesGivenUp(for: itemId) != $0.timesGivenUp } ?? false
            var attempts: AllstarrPlaybackAttempts?
            if let request = AllstarrPlaybackRequests.latest(for: itemId), request != earlier {
                attempts = try? await context.service?.playbackAttempts(requestId: request)
            }
            guard !Task.isCancelled else { return }
            let notice: String?
            if isGivenUp {
                notice = SourcePickNotice.text(wanted: wanted, givenUpAfter: attempts, playing: before?.provider)
            } else if let attempts, attempts.isSettled {
                notice = SourcePickNotice.text(wanted: wanted, attempts: attempts)
            } else {
                continue
            }
            guard let notice else { return }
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
