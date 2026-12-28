import Foundation
import Observation
import SongbirdModels
import Synchronization
import Testing

struct ForYouMixTileTests {
    private let english = Locale(identifier: "en_US")

    @Test func aReleaseOpensAsItsAlbum() {
        let release = AllstarrRelease(
            id: "nightshift", title: "Nightshift", kind: "album", date: "2026-11-01",
            artist: .init(artistId: "marlowe", name: "Marlowe Kane"), albumId: "album-nightshift", coverURL: nil
        )
        #expect(
            release.album
                == AlbumSummary(id: "album-nightshift", title: "Nightshift", artist: "Marlowe Kane", year: 2026))
    }

    @Test func fixedScheduleMixesShowTheirRefreshDay() {
        #expect(subtitle(kind: "discover-weekly", "New to you, based on your taste") == "Monday")
        #expect(subtitle(kind: "release-radar", "New from 4 artists you follow or play") == "Friday")
        #expect(subtitle(kind: "on-repeat", "Your most played, last 30 days") == "Today")
    }

    @Test func aRefreshDayInTheDescriptionIsKept() {
        #expect(subtitle(kind: "chill", "Music for chill, updated Monday") == "Monday")
        #expect(subtitle(kind: "focus", "Updated every Thursday.") == "Thursday")
        #expect(
            subtitle(kind: "focus", "Music for focus, updated Monday", locale: Locale(identifier: "fr_FR")) == "Lundi")
    }

    @Test func linkedPlaylistsShowTheirSource() {
        #expect(subtitle(kind: "external", "From Last.fm") == "Last.fm")
        #expect(subtitle(kind: "external", "from ListenBrainz") == "ListenBrainz")
        // A phrase isn't a source name, so it stays as written.
        #expect(subtitle(kind: "external", "From your linked playlist") == "From your linked playlist")
    }

    @Test func notPlayedSinceBecomesAShortDate() {
        #expect(subtitle(kind: "rewind", "Not played since October 2025") == "Since Oct 2025")
        #expect(subtitle(kind: "rewind", "Loved, not played since May 2024") == "Since May 2024")
        #expect(subtitle(kind: "rewind", "Not played since May") == "Since May")
        #expect(subtitle(kind: "rewind", "Not played since 2023") == "Since 2023")
    }

    @Test func otherDescriptionsStayAsWrittenOnOneLine() {
        #expect(
            subtitle(kind: "rewind", "Songs you loved and haven't played lately")
                == "Songs you loved and haven't played lately")
        #expect(subtitle(kind: "rewind", "Not played since you moved") == "Not played since you moved")
        #expect(subtitle(kind: "rewind", " Back in\nrotation ") == "Back in rotation")
    }

    @Test func blankOrRepeatedDescriptionsFallBackToTheSongCount() {
        #expect(subtitle(kind: "rewind", "", count: 1) == "1 song")
        #expect(subtitle(kind: "rewind", "Made for you · Rewind", count: 38) == "38 songs")
        #expect(subtitle(kind: "rewind", " ", count: 0) == "")
    }

    @Test func lockedMixesSayWhyInAWordOrTwo() {
        #expect(subtitle(kind: "discover-weekly", "New to you", state: .building) == "Building…")
        #expect(subtitle(kind: "rewind", "Songs you loved", state: .needsListening) == "Listen more")
        #expect(subtitle(kind: "rewind", "Songs you loved", state: .empty) == "No songs yet")
    }

    @Test func readyMixesComeFirstSixToAPage() {
        let states: [(String, AllstarrMix.State)] = [
            ("rewind", .needsListening), ("discover", .ready), ("focus", .building), ("chill", .ready),
            ("radar", .ready), ("empty", .empty), ("repeat", .ready), ("loved", .ready), ("party", .ready),
        ]
        let pages = ForYouFormatting.pages(states, size: 6) { $0.1 == .ready }
        #expect(
            pages.map { $0.map(\.0) } == [
                ["discover", "chill", "radar", "repeat", "loved", "party"],
                ["rewind", "focus", "empty"],
            ])
        #expect(ForYouFormatting.pages([Int](), size: 6) { _ in true }.isEmpty)
        #expect(ForYouFormatting.pages([1, 2, 3], size: 0) { _ in true }.isEmpty)
    }

    @Test(arguments: ["yourServices", "madeForYou", nil] as [String?])
    func serviceFeedsUseOnlyTheServersSection(section: String?) {
        let mix = storedMix("feed", kind: "external", section: section)
        #expect(mix.isFromYourServices == (section == "yourServices"))
    }

    @Test func forYouSplitsMixesWithoutRepeatingServiceFeeds() {
        let mixes = [
            storedMix("discover", kind: "discover-weekly", section: "madeForYou"),
            storedMix("chart", kind: "external", section: "yourServices"),
            storedMix("daily-1", kind: "daily-mix", section: "madeForYou"),
            storedMix("daily-feed", kind: "daily-mix", section: "yourServices"),
            storedMix("legacy-external", kind: "external"),
            storedMix("daily-2", kind: "daily-mix"),
            storedMix("repeat", kind: "on-repeat", section: "madeForYou"),
            storedMix("named-daily", kind: "external", name: "Daily Mix from Spotify", section: "yourServices"),
        ]
        let sections = ForYouFormatting.splitMixes(mixes)

        #expect(sections.daily.map(\.id) == ["daily-1", "daily-2"])
        #expect(sections.madeForYou.map(\.id) == ["discover", "legacy-external", "repeat"])
        #expect(sections.yourServices.map(\.id) == ["chart", "daily-feed", "named-daily"])
        #expect(ForYouFormatting.splitMixes([]).yourServices.isEmpty)
    }

    @Test func olderServersKeepTheExistingDailyAndPersonalSplit() {
        let mixes = [
            storedMix("daily", kind: "daily-mix"),
            storedMix("named-daily", kind: "external", name: "Daily Mix 2"),
            storedMix("discover", kind: "discover-weekly"),
            storedMix("external", kind: "external"),
        ]
        let sections = ForYouFormatting.splitMixes(mixes)

        #expect(sections.daily == mixes.filter(\.isDaily))
        #expect(sections.madeForYou == mixes.filter { !$0.isDaily })
        #expect(sections.yourServices.isEmpty)
    }

    /// An id is never shown raw: an album page opened by its older id said "deezer".
    @Test(arguments: [
        ("deezer", "Deezer"), ("orbit-music", "Orbit Music"), ("somenewservice", "Somenewservice"),
        ("lastfm", "Last.fm"), ("listenbrainz", "ListenBrainz"),
    ])
    func anIdTheServerHasNotNamedReadsAsWords(id: String, name: String) {
        #expect(ForYouFormatting.serviceName(id, names: ServiceNames()) == name)
    }

    /// A page up before any answer had named its service wrote the id as words, and that was then taken for its name.
    @Test func aNameTheAppMadeUpIsNotRememberedAsTheServers() {
        let id = "comet-\(UUID().uuidString.lowercased())"
        let made = ForYouFormatting.serviceProvider(id)
        #expect(made?.name.hasPrefix("Comet") == true)
        #expect(ServiceNames.shared.name(for: id) == nil)
        _ = AllstarrProvider(id: id, name: "Comet Music", iconURL: nil)
        #expect(ForYouFormatting.serviceName(id) == "Comet Music")
    }

    @Test func serviceNamesOutliveARunOfTheApp() {
        let kept = Mutex<[String: String]>([:])
        let first = ServiceNames()
        first.restore([:]) { names in kept.withLock { $0 = names } }
        first.remember("Orbit", for: "relay-orbit")
        first.remember("Comet", for: "comet")
        let second = ServiceNames()
        // Said before the kept names were read: it stands.
        second.remember("Comet Music", for: "comet")
        second.restore(kept.withLock { $0 }) { _ in }
        #expect(second.name(for: "relay-orbit") == "Orbit")
        #expect(second.name(for: "comet") == "Comet Music")
    }

    @MainActor @Test func aPageThatShowsAServiceHearsOfItsName() async {
        let names = ServiceNames()
        await confirmation { changed in
            await withCheckedContinuation { continuation in
                withObservationTracking {
                    _ = ForYouFormatting.serviceName("relay-orbit", names: names)
                } onChange: {
                    changed()
                    continuation.resume()
                }
                names.remember("Orbit", for: "relay-orbit")
            }
        }
        #expect(ForYouFormatting.serviceName("relay-orbit", names: names) == "Orbit")
    }

    /// An album's page opened by its id alone said "Orbit Download": the ids of a service's items are spelled otherwise
    /// than the service's own.
    @Test func aServicesItemsTeachItsNameForTheirSpelling() {
        let names = ServiceNames()
        names.remember("Orbit Music", forItem: "ext-orbit-download-album-12")
        names.remember("Comet", forItem: "ext-comet-kit-artist-7")
        #expect(ForYouFormatting.serviceName("orbit-download", names: names) == "Orbit Music")
        #expect(ForYouFormatting.serviceName("comet-kit", names: names) == "Comet")
        // A song's first id can be another service's, and a library id or a missing name says nothing.
        names.remember("Orbit Music", forItem: "ext-lantern-song-3")
        names.remember("Orbit Music", forItem: "a-album-3")
        names.remember(nil, forItem: "ext-lantern-album-3")
        #expect(names.name(for: "lantern") == nil && names.name(for: "a") == nil)
    }

    @Test func theServersOwnNameForAServiceComesFirst() {
        let names = ServiceNames()
        names.remember("Orbit", for: "relay-orbit-web")
        names.remember("relay-comet", for: "relay-comet")
        #expect(ForYouFormatting.serviceName("relay-orbit-web", names: names) == "Orbit")
        // An id sent as its own name is no name.
        #expect(ForYouFormatting.serviceName("relay-comet", names: names) == "Relay Comet")
        names.remember("Orbit Music", for: "relay-orbit-web")
        #expect(ForYouFormatting.serviceName("relay-orbit-web", names: names) == "Orbit Music")
    }

    @Test(arguments: [
        ("orbit", "Orbit"), ("orbit-music", "Orbit Music"), ("lastfm", "Last.fm"), ("listenbrainz", "ListenBrainz"),
    ])
    func serviceLineNamesTheProviderWithoutEmptySongFacts(source: String, name: String) throws {
        var summary = storedMix("feed", kind: "external", section: "yourServices").summary
        summary.source = source
        let feed = ForYouStoredMix(summary: summary, coverURL: nil)
        let provider = try #require(feed.serviceProvider)

        #expect(feed.isReady)
        #expect(feed.serviceLine == name)
        #expect(feed.serviceAccessibilityLabel == "feed, from \(name)")
        #expect(provider.id == source)
        #expect(provider.iconURL == nil)
        #expect(provider.glyphURL?.query() == "variant=glyph&format=png")

        summary.inApps = true
        let synced = ForYouStoredMix(summary: summary, coverURL: nil)
        #expect(synced.serviceLine == "\(name) · In your apps")
        #expect(synced.serviceAccessibilityLabel == "feed, from \(name), in your apps")
    }

    private func storedMix(_ id: String, kind: String, name: String? = nil, section: String? = nil) -> ForYouStoredMix {
        ForYouStoredMix(
            summary: AllstarrMix(
                id: id, kind: kind, name: name ?? id, description: "", state: .ready,
                itemCount: 0, duration: 0, updatedAt: nil, coverURL: nil, inApps: false, playlistId: nil,
                section: section, source: "spotify"
            ), coverURL: nil)
    }

    private func subtitle(
        kind: String, _ description: String, state: AllstarrMix.State = .ready, count: Int = 25, locale: Locale? = nil
    ) -> String {
        ForYouFormatting.tileSubtitle(
            AllstarrMix(
                id: kind, kind: kind, name: kind.capitalized, description: description, state: state,
                itemCount: count, duration: 0, updatedAt: nil, coverURL: nil, inApps: true, playlistId: nil
            ), locale: locale ?? english)
    }
}
