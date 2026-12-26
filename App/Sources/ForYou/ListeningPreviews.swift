import SongbirdModels
import SwiftUI

#if DEBUG
/// Made-up listening for previews; no names from a real library.
private enum ListeningPreviewData {
    static let calendar = Calendar.current
    static let now = Date(timeIntervalSince1970: 1_794_200_400)
    static let year = calendar.component(.year, from: now)

    static func days(_ count: Int) -> [ListeningStats.Bucket] {
        let today = calendar.startOfDay(for: now)
        let plays = [12, 30, 8, 22, 41, 18, 27, 5, 33, 19, 24, 0, 16, 29]
        return (0..<count).compactMap { offset in
            calendar.date(byAdding: .day, value: offset - count + 1, to: today).map {
                ListeningStats.Bucket(start: $0, playCount: plays[offset % plays.count])
            }
        }
    }

    static func months(in year: Int, scale: Double = 1) -> [ListeningStats.Bucket] {
        let plays = [80, 95, 110, 70, 130, 150, 120, 90, 140, 175, 60]
        return plays.enumerated().compactMap { index, count in
            calendar.date(from: DateComponents(year: year, month: index + 1, day: 1)).map {
                ListeningStats.Bucket(start: $0, playCount: Int(Double(count) * scale))
            }
        }
    }

    static let hours = [0, 0, 0, 0, 0, 0, 1, 4, 9, 12, 10, 8, 7, 9, 11, 14, 18, 25, 30, 22, 15, 9, 4, 1]

    static let songs: [ListeningStats.Song] = [
        .init(
            id: "s1", title: "Harbor Lights", artist: "The Tidelines", album: "Tidewater", albumId: "a1", playCount: 87,
            artworkURL: SampleCovers.url("Harbor Lights")),
        .init(
            id: "s2", title: "Salt & Static", artist: "Paper Harbor", album: "Salt & Static", albumId: "a2",
            playCount: 64, artworkURL: SampleCovers.url("Salt & Static")),
        .init(
            id: "s3", title: "Nightshift", artist: "Marlowe Kane", album: "Nightshift", albumId: "a3", playCount: 51,
            artworkURL: SampleCovers.url("Nightshift")),
        .init(
            id: "s4", title: "Paper Lanterns", artist: "The Lantern Choir", playCount: 40,
            artworkURL: SampleCovers.url("Paper Lanterns")),
        .init(
            id: "s5", title: "Slow Tide", artist: "Harbor & Vale", playCount: 33,
            artworkURL: SampleCovers.url("Slow Tide")),
        .init(
            id: "s6", title: "Glasshouse", artist: "Paper Harbor", playCount: 29,
            artworkURL: SampleCovers.url("Glasshouse")),
        .init(
            id: "s7", title: "Northern Line", artist: "The Tidelines", playCount: 24,
            artworkURL: SampleCovers.url("Northern Line")),
    ]

    static let artists: [ListeningStats.Artist] = [
        .init(id: "r1", name: "The Tidelines", playCount: 312, artworkURL: SampleCovers.url("The Tidelines")),
        .init(id: "r2", name: "Paper Harbor", playCount: 204, artworkURL: SampleCovers.url("Paper Harbor")),
        .init(id: "r3", name: "Marlowe Kane", playCount: 150, artworkURL: SampleCovers.url("Marlowe Kane")),
        .init(id: "r4", name: "The Lantern Choir", playCount: 98, artworkURL: SampleCovers.url("The Lantern Choir")),
        .init(id: "r5", name: "Harbor & Vale", playCount: 61, artworkURL: SampleCovers.url("Harbor & Vale")),
    ]

    static let albums: [ListeningStats.Album] = [
        .init(
            id: "a1", title: "Tidewater", artist: "The Tidelines", playCount: 140,
            artworkURL: SampleCovers.url("Tidewater")),
        .init(
            id: "a2", title: "Salt & Static", artist: "Paper Harbor", playCount: 96,
            artworkURL: SampleCovers.url("Salt & Static")),
        .init(
            id: "a3", title: "Nightshift", artist: "Marlowe Kane", playCount: 71,
            artworkURL: SampleCovers.url("Nightshift")),
        .init(
            id: "a4", title: "Lanterns", artist: "The Lantern Choir", playCount: 44,
            artworkURL: SampleCovers.url("Lanterns")),
    ]

    static let genres: [ListeningStats.Genre] = [
        .init(name: "indie pop", playCount: 400), .init(name: "dream pop", playCount: 260),
        .init(name: "shoegaze", playCount: 140), .init(name: "folk", playCount: 90),
    ]

    static let newArtists: [ListeningStats.Artist] = [
        .init(
            id: "n1", name: "Copper Fields", playCount: 18, artworkURL: SampleCovers.url("Copper Fields"),
            firstPlayAt: now.addingTimeInterval(-86_400 * 40)),
        .init(
            id: "n2", name: "The Quiet Hours", playCount: 11, artworkURL: SampleCovers.url("The Quiet Hours"),
            firstPlayAt: now.addingTimeInterval(-86_400 * 12)),
        .init(id: "n3", name: "Vesper Lane", playCount: 7, artworkURL: SampleCovers.url("Vesper Lane")),
    ]

    static let lastMonth = ListeningStats(
        period: .month, playCount: 612, activeDays: 27, uniqueSongs: 240, uniqueArtists: 88, estimatedTime: 140_000,
        observedSince: now.addingTimeInterval(-86_400 * 400), coverage: 1, importedCount: 0, shortPlayCount: 14,
        topSongs: songs, topArtists: artists, topAlbums: albums, topGenres: genres, newArtists: newArtists,
        newArtistCount: 9, timeline: days(30), timelineUnit: .day, byHour: hours,
        biggestDay: ListeningStats.Bucket(start: now.addingTimeInterval(-86_400 * 6), playCount: 41),
        longestStreakDays: 12
    )

    static let thisYear = ListeningStats(
        period: .year, year: year, playCount: 1_220, activeDays: 251, uniqueSongs: 380, uniqueArtists: 120,
        estimatedTime: 266_400, observedSince: now.addingTimeInterval(-86_400 * 400), coverage: 1,
        topSongs: songs, topArtists: artists, topAlbums: albums, topGenres: genres, newArtists: newArtists,
        newArtistCount: 31, timeline: months(in: year), timelineUnit: .month, byHour: hours,
        biggestDay: ListeningStats.Bucket(start: now.addingTimeInterval(-86_400 * 28), playCount: 88),
        longestStreakDays: 19
    )

    static let lastYear = ListeningStats(
        period: .year, year: year - 1, playCount: 1_020, activeDays: 230, uniqueSongs: 330, uniqueArtists: 104,
        estimatedTime: 220_000,
        topArtists: [.init(id: "r2", name: "Paper Harbor", playCount: 180)], newArtistCount: 24,
        timeline: months(in: year - 1, scale: 0.8), timelineUnit: .month
    )

    static let taste = ListeningTaste(
        lately: .init(
            tags: [
                .init(name: "dream pop", strength: 88), .init(name: "shoegaze", strength: 71),
                .init(name: "indie pop", strength: 64), .init(name: "ambient", strength: 40),
            ],
            artists: [
                .init(name: "Paper Harbor", strength: 90, id: "r2"),
                .init(name: "Copper Fields", strength: 58, id: "n1"),
            ]
        ),
        usually: .init(
            tags: [
                .init(name: "indie pop", strength: 92), .init(name: "folk", strength: 66),
                .init(name: "dream pop", strength: 50),
            ],
            artists: [
                .init(name: "The Tidelines", strength: 95, id: "r1"),
                .init(name: "Paper Harbor", strength: 70, id: "r2"),
            ]
        ),
        latelyWeight: 0.35, usesImportedHistory: true,
        nudges: [
            .init(name: "jazz", kind: "tag", direction: .less),
            .init(name: "Vesper Lane", kind: "artist", direction: .more),
        ]
    )

    static let sound = ListeningSound(
        traits: [
            .init(name: "Energetic", difference: 0.12, lean: .above),
            .init(name: "Danceable", difference: 0.05, lean: .above),
            .init(name: "Happy", difference: -0.03, lean: .below),
            .init(name: "Relaxed", difference: 0.08, lean: .above),
            .init(name: "Festive", difference: -0.1, lean: .below),
            .init(name: "Intense", difference: 0, lean: .even),
            .init(name: "Melancholy", difference: -0.06, lean: .below),
        ],
        tempo: 122, libraryTempo: 116, songCount: 340, librarySongCount: 12_000
    )

    static let keepListening = ListeningSound(traits: [], songCount: 12, isReady: false)

    static let source = HomeSourceID(accountID: nil, connection: nil)
}

/// `fixture-listening`: Your listening with made-up plays and no server; `fixture-listening:error` shows its
/// parts failing to load, `fixture-listening:rows` opens at the end of the page, on its lists of songs.
struct ListeningFixtureScreen: View {
    var hasError = false
    var opensAtEnd = false

    var body: some View {
        NavigationStack {
            ListeningStatsContent(
                period: .constant(.month), stats: hasError ? nil : ListeningPreviewData.lastMonth,
                hasError: hasError, showsTaste: true, showsHistory: true,
                recentPlays: hasError
                    ? nil
                    : [
                        AllstarrPlay(
                            itemId: "harbor-lights", title: "Harbor Lights", artist: "The Tidelines",
                            artworkURL: SampleCovers.url("Harbor Lights"),
                            playedAt: .now.addingTimeInterval(-7_200)
                        ),
                        AllstarrPlay(
                            itemId: nil, title: "Paper Lanterns", artist: "The Lantern Choir",
                            artworkURL: SampleCovers.url("Paper Lanterns"),
                            playedAt: .now.addingTimeInterval(-10_800)
                        ),
                    ],
                historyFailed: hasError, refresh: {}
            )
            .defaultScrollAnchor(opensAtEnd ? .bottom : .top)
            // Taps on the artist and album cards push a stand-in page, so a tour can tell a card that opens from
            // one that doesn't.
            .navigationDestination(for: AnyHashable.self) { value in
                Text(verbatim: "Opened \(value)")
                    .accessibilityIdentifier("listening-fixture-opened")
            }
        }
    }
}

#Preview("Your listening") {
    NavigationStack {
        ListeningStatsContent(
            period: .constant(.month), stats: ListeningPreviewData.lastMonth, showsTaste: true, refresh: {})
    }
}

#Preview("Your listening · Loading · Dark") {
    NavigationStack {
        ListeningStatsContent(period: .constant(.week), stats: nil, isLoading: true, refresh: {})
    }
    .preferredColorScheme(.dark)
}

#Preview("Your listening · Error") {
    NavigationStack {
        ListeningStatsContent(period: .constant(.all), stats: nil, hasError: true, refresh: {})
    }
}

#Preview("Your listening · You sheet") {
    NavigationStack {
        ListeningStatsContent(
            period: .constant(.year), stats: ListeningPreviewData.thisYear, showsTaste: true, refresh: {})
    }
    .environment(\.listeningContext, .settings)
}

#Preview("Your listening · Accessibility") {
    NavigationStack {
        ListeningStatsContent(period: .constant(.month), stats: ListeningPreviewData.lastMonth, refresh: {})
    }
    .dynamicTypeSize(.accessibility3)
}

#Preview("Recap") {
    NavigationStack {
        ListeningRecapContent(
            year: .constant(ListeningPreviewData.year),
            years: [ListeningPreviewData.year, ListeningPreviewData.year - 1],
            stats: ListeningPreviewData.thisYear, previous: ListeningPreviewData.lastYear,
            now: ListeningPreviewData.now, refresh: {}
        )
    }
}

#Preview("Recap · Dark") {
    NavigationStack {
        ListeningRecapContent(
            year: .constant(ListeningPreviewData.year - 1),
            years: [ListeningPreviewData.year, ListeningPreviewData.year - 1],
            stats: ListeningPreviewData.lastYear, now: ListeningPreviewData.now, refresh: {}
        )
    }
    .preferredColorScheme(.dark)
}

#Preview("Your taste") {
    NavigationStack {
        ListeningTasteContent(taste: ListeningPreviewData.taste, sound: ListeningPreviewData.sound, refresh: {})
    }
}

#Preview("Your taste · Keep listening · Dark") {
    NavigationStack {
        ListeningTasteContent(taste: ListeningPreviewData.taste, sound: ListeningPreviewData.keepListening, refresh: {})
    }
    .preferredColorScheme(.dark)
}

#Preview("For You · Your listening") {
    ScrollView {
        ForYouListeningSection(
            card: ForYouListeningCard(
                source: ListeningPreviewData.source, summary: ListeningPreviewData.lastMonth, showsStats: true,
                showsTaste: true
            ))
        ForYouListeningSection(
            card: ForYouListeningCard(
                source: ListeningPreviewData.source, isLoading: true, showsStats: true, showsTaste: false
            )
        )
        .padding(.top, 24)
    }
}
#endif
