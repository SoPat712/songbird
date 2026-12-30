import Foundation
import ServerKit
import SongbirdModels
import Testing

struct ItemFactsSourceTests {
    @Test(arguments: ["jellyfin", "navidrome", "subsonic"])
    func libraryFactsChooseTheirServerBeforeCapabilitiesOrPlayback(id: String) {
        let provider = sourceProvider(id)
        let facts = sourceFacts(isExternal: false, provider: provider)
        let source = ItemFactsSource(
            facts: facts, playback: sourcePlayback(provider: sourceProvider("service")),
            isAllstarr: true, libraryProvider: sourceProvider("fallback")
        )

        #expect(source.provider == provider)
        #expect(ItemFactsStore.sourceProvider(for: facts) == provider)
        #expect(source.showsPlaybackSource)
        #expect(!source.isExternal)
        #expect(!source.canRematch)
    }

    @Test func libraryFallsBackToCapabilitiesBeforePlaybackFactsArrive() {
        let provider = sourceProvider("navidrome")
        let facts = sourceFacts(isExternal: false, provider: nil)
        let source = ItemFactsSource(facts: facts, isAllstarr: true, libraryProvider: provider)

        #expect(source.provider == provider)
        #expect(source.showsPlaybackSource)
        #expect(source.keep == nil)
        #expect(!source.canRematch)
        let olderServer = ItemFactsSource(facts: facts, isAllstarr: true)
        #expect(olderServer.provider == nil)
        #expect(!olderServer.showsPlaybackSource)
    }

    @Test(arguments: [AllstarrKeepState.none, .inProgress, .kept, .failed])
    func streamedRowsKeepTheirServiceIconAndActions(keep: AllstarrKeepState) {
        let provider = sourceProvider("service")
        let facts = sourceFacts(isExternal: true, provider: provider, keep: keep)
        let source = ItemFactsSource(
            facts: facts, isAllstarr: true, libraryProvider: sourceProvider("jellyfin")
        )

        #expect(source.provider == provider)
        #expect(source.keep?.state == keep)
        #expect(source.isExternal)
        #expect(source.canRematch)
        #expect(!source.showsPlaybackSource)
    }

    @Test func streamedPlaybackUsesItsServingProvider() {
        let servingProvider = sourceProvider("serving")
        let source = ItemFactsSource(
            facts: sourceFacts(isExternal: true, provider: sourceProvider("catalog")),
            playback: sourcePlayback(provider: servingProvider), isAllstarr: true,
            libraryProvider: sourceProvider("jellyfin")
        )

        #expect(source.provider == servingProvider)
        #expect(!source.isDeliveryUnknown)
        #expect(source.showsPlaybackSource)
        #expect(source.canRematch)
    }

    @Test(arguments: [false, true])
    func keptPlaybackDoesNotReplaceTheServingRouteWithTheLibrary(cached: Bool) {
        let facts = sourceFacts(isExternal: true, provider: sourceProvider("service"), keep: .kept)
        let source = ItemFactsSource(
            facts: facts, playback: sourcePlayback(provider: nil, cached: cached),
            isAllstarr: true, libraryProvider: sourceProvider("jellyfin")
        )

        #expect(source.provider == nil)
        #expect(source.showsPlaybackSource == cached)
        #expect(!source.isDeliveryUnknown)
        #expect(source.keep?.state == .kept)
        #expect(source.canRematch)
    }

    @Test(arguments: [AllstarrKeepState.none, .inProgress, .failed])
    func aSongDeliveredByAnUnknownServiceNamesWhereItWasFound(keep: AllstarrKeepState) {
        let found = sourceProvider("catalog")
        let source = ItemFactsSource(
            facts: sourceFacts(isExternal: true, provider: found, keep: keep),
            playback: sourcePlayback(provider: nil), isAllstarr: true, libraryProvider: sourceProvider("jellyfin")
        )

        #expect(source.provider == found)
        #expect(source.isDeliveryUnknown)
        #expect(source.showsPlaybackSource)
    }

    @Test func missingStreamedProviderDoesNotFallBackToTheLibrary() {
        let source = ItemFactsSource(
            facts: sourceFacts(isExternal: true, provider: nil),
            playback: sourcePlayback(provider: nil, cached: true),
            isAllstarr: true, libraryProvider: sourceProvider("jellyfin")
        )

        #expect(source.provider == nil)
        #expect(!source.showsPlaybackSource)
        #expect(source.canRematch)
    }

    @Test(arguments: [false, true])
    func disconnectedAllstarrShowsNoSourceIcons(isExternal: Bool) {
        let facts = sourceFacts(isExternal: isExternal, provider: sourceProvider("service"), keep: .kept)
        let source = ItemFactsSource(
            facts: facts,
            playback: sourcePlayback(provider: sourceProvider("jellyfin"), cached: true),
            isAllstarr: false, libraryProvider: sourceProvider("navidrome")
        )

        #expect(source.provider == nil)
        #expect(!source.showsPlaybackSource)
        #expect(!source.canRematch)
        #expect(ItemFactsStore.sourceProvider(for: facts, isAllstarr: false) == nil)
    }

    @Test(arguments: [AllstarrKeepState.none, .inProgress, .kept, .failed])
    func libraryProviderNeverEnablesStreamedActionsOrCopyBadges(keep: AllstarrKeepState) {
        let facts = sourceFacts(isExternal: false, provider: sourceProvider("jellyfin"), keep: keep)
        let source = ItemFactsSource(
            facts: facts, playback: sourcePlayback(provider: sourceProvider("jellyfin"), cached: true),
            isAllstarr: true
        )

        #expect(source.provider?.id == "jellyfin")
        #expect(!source.isExternal)
        #expect(!source.canRematch)
        #expect(source.keep == nil)
    }

    @Test func playbackProviderCannotClassifyUnknownSongsAsStreamed() {
        let source = ItemFactsSource(
            facts: nil, playback: sourcePlayback(provider: sourceProvider("jellyfin")),
            isAllstarr: true, libraryProvider: sourceProvider("jellyfin")
        )

        #expect(source.provider == nil)
        #expect(!source.showsPlaybackSource)
        #expect(!source.canRematch)
        #expect(source.keep == nil)
    }
}

private func sourceProvider(_ id: String) -> AllstarrProvider {
    AllstarrProvider(
        id: id, name: id.capitalized,
        iconURL: URL(string: "/allstarr/v1/providers/\(id)/icon"),
        glyphURL: URL(string: "/allstarr/v1/providers/\(id)/glyph")
    )
}

private func sourceFacts(
    isExternal: Bool, provider: AllstarrProvider?, keep: AllstarrKeepState = .none
) -> ItemFacts {
    ItemFacts(
        id: "song", isExternal: isExternal, canonicalRecordingId: nil, isrc: nil,
        provider: provider, audio: nil, explicit: nil, saved: true,
        keep: .init(state: keep, progress: nil), match: nil,
        lyrics: .init(available: false, format: nil, source: nil)
    )
}

private func sourcePlayback(provider: AllstarrProvider?, cached: Bool = false) -> PlaybackFacts {
    PlaybackFacts(
        provider: provider, accountScope: nil, cached: cached, delivered: nil,
        routeReason: nil, itemId: "song", startedAt: .distantPast
    )
}
