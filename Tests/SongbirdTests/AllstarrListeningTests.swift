import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

/// allstarr's listening answers are read leniently: the documented shape, the spellings it might use
/// instead, and entries that can't be read all come out as something a page can show.
struct AllstarrListeningTests {
    private let connection = JellyfinConnection(
        baseURL: URL(string: "https://music.example.test/jellyfin")!,
        authorization: #"MediaBrowser Client="Songbird", DeviceId="device-1", Token="test-token""#,
        deviceId: "device-1", userId: "user-1", isAllstarr: true
    )
    private let newYork = TimeZone(identifier: "America/New_York")!

    @Test func hourLabelsKeepTheirWallClockHoursOnAFallBackDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYork
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        let nextDay = try #require(calendar.date(byAdding: .day, value: 1, to: day))
        #expect(nextDay.timeIntervalSince(day) == 25 * 3_600)
        let style = Date.FormatStyle(date: .omitted, time: .omitted, calendar: calendar, timeZone: newYork).hour()
        var labels: [String] = []
        for hour in 0..<24 {
            let wallClock = try #require(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day))
            let label = ListeningFormatting.hour(hour, calendar: calendar, referenceDate: day)
            #expect(label == wallClock.formatted(style))
            #expect(ListeningFormatting.hour(hour, calendar: calendar) == label)
            labels.append(label)
        }
        #expect(Set(labels).count == 24)
    }

    /// The stats: artwork as `{url}`, top songs as rows naming the ids the app plays and opens by.
    @Test func statsReadTheServersRows() throws {
        let json = #"""
            {"playCount":12,"activeDays":3,
             "topSongs":[
               {"trackId":"trk_1","aliases":["library-song","ext-allstarr-song-1"],"libraryItemId":"library-song","title":"In the Library",
                "artist":"Stonefox feat. Guest",
                "artists":[{"id":"art_1","name":"Stonefox","libraryId":"library-artist"},{"id":null,"name":"Guest"}],
                "album":{"id":"alb_1","name":"Dreamstate","libraryId":"library-album"},"playCount":9,"artwork":{"url":"/allstarr/v1/artwork/one"}},
               {"trackId":"trk_2","aliases":["ext-deezer-song-2"],"libraryItemId":null,"title":"On a Service",
                "artist":"Orbit",
                "artists":[{"id":"art_2","name":"Orbit","aliases":["ext-deezer-artist-7"]},{"id":null,"name":"Guest"}],
                "album":{"id":"alb_2","name":"Far","aliases":["ext-deezer-album-9"]},"playCount":2,"artwork":null},
               {"trackId":"trk_3","aliases":[],"libraryItemId":null,"title":"Only allstarr ids",
                "artists":[{"id":"art_3","name":"Nobody"}],"album":{"id":"alb_3","name":"Nowhere"},"playCount":1,"artwork":null}
             ],
             "topArtists":[{"id":"art_1","name":"Stonefox","playCount":9,"artwork":{"url":"/allstarr/v1/artwork/artist"}},
                           {"id":"art_9","name":"In the Library","playCount":4,"artwork":null,"libraryId":"library-artist-9"}],
             "topAlbums":[{"id":"alb_1","title":"Dreamstate","artist":"Stonefox","playCount":9,"artwork":{"url":"/allstarr/v1/artwork/album"},"libraryId":"library-album"}]}
            """#
        let answer = try JSONDecoder().decode(ListeningStatsAnswer.self, from: Data(json.utf8))
        let stats = answer.stats(period: .month, year: nil, timeZone: newYork, connection: connection)

        #expect(stats.topSongs.map(\.id) == ["library-song", "ext-deezer-song-2", nil])
        // The server's own line stays where it names every artist; one that names only the first gives way.
        #expect(stats.topSongs.map(\.artist) == ["Stonefox feat. Guest", "Orbit & Guest", "Nobody"])
        #expect(stats.topSongs.map(\.artistId) == ["library-artist", "ext-deezer-artist-7", nil])
        #expect(stats.topSongs.map(\.albumId) == ["library-album", "ext-deezer-album-9", nil])
        #expect(stats.topSongs.map(\.album) == ["Dreamstate", "Far", "Nowhere"])
        #expect(stats.topSongs.first?.artworkURL?.path.hasSuffix("/allstarr/v1/artwork/one") == true)
        #expect(stats.topSongs.first?.playCount == 9)
        // An artist named only by allstarr's id opens no page, so it carries none.
        #expect(
            stats.topArtists.first?.id == nil
                && stats.topArtists.first?.artworkURL?.path.hasSuffix("/artwork/artist") == true)
        #expect(stats.topArtists.last?.id == "library-artist-9")
        #expect(stats.topAlbums.first?.id == "library-album" && stats.topAlbums.first?.artworkURL != nil)
    }

    @Test func statsReadThePublishedSchema() throws {
        let answer = try JSONDecoder().decode(ListeningStatsAnswer.self, from: Data(Self.publishedStatsJSON.utf8))
        let stats = answer.stats(period: .year, year: 2026, timeZone: newYork, connection: connection)

        #expect(answer.periodFrom == .text("2026-01-01T05:00:00Z"))
        #expect(answer.periodTo == .text("2027-01-01T05:00:00Z"))
        #expect(answer.periodTimeZoneID == "America/New_York")
        #expect(answer.unknownSongIdentityCount == 3)
        #expect(answer.unknownDurationCount == 5)
        #expect(stats.period == .year && stats.year == 2026)
        #expect(stats.playCount == 1_204 && stats.activeDays == 210)
        #expect(stats.uniqueSongs == 380 && stats.uniqueArtists == 120)
        #expect(stats.estimatedTime == 266_400)
        #expect(stats.coverage == nil)
        #expect(stats.importedCount == 17 && stats.shortPlayCount == 42)
        #expect(stats.observedSince == ListeningMoment.text("2024-03-01T00:00:00Z").date(in: newYork))
        #expect(stats.firstPlayAt == ListeningMoment.text("2024-03-02T18:04:05.250Z").date(in: newYork))

        let song = try #require(stats.topSongs.first)
        #expect(song.id == nil && song.artistId == nil && song.albumId == nil)
        #expect(song.title == "Harbor Lights" && song.artist == "The Tidelines" && song.album == "Tidewater")
        #expect(song.playCount == 87)
        #expect(
            song.artworkURL
                == URL(
                    string:
                        "https://music.example.test/jellyfin/allstarr/v1/me/stats/art?kind=song&title=Harbor%20Lights"))
        #expect(stats.topSongs.last?.album == nil && stats.topSongs.last?.artworkURL == nil)
        let artist = try #require(stats.topArtists.first)
        #expect(artist.id == nil && artist.name == "The Tidelines" && artist.playCount == 312)
        #expect(
            artist.artworkURL
                == URL(
                    string:
                        "https://music.example.test/jellyfin/allstarr/v1/me/stats/art?kind=artist&name=The%20Tidelines")
        )
        let album = try #require(stats.topAlbums.first)
        #expect(album.id == nil && album.title == "Tidewater" && album.artist == "The Tidelines")
        #expect(album.playCount == 140)
        #expect(
            album.artworkURL
                == URL(
                    string: "https://music.example.test/jellyfin/allstarr/v1/me/stats/art?kind=album&title=Tidewater"))
        #expect(
            stats.topGenres == [.init(name: "indie pop", playCount: 400), .init(name: "dream pop", playCount: 200)])
        #expect(stats.newArtists == [.init(name: "Low Hum", playCount: 12)])
        #expect(stats.newArtistCount == 31)
        #expect(stats.timelineUnit == .month && stats.timeline.map(\.playCount) == [80, 95])
        #expect(stats.timeline.first?.start == ListeningMoment.text("2026-01").date(in: newYork))
        #expect(stats.byHour.count == 24 && stats.peakHour == 18)
        #expect(stats.biggestDay?.start == ListeningMoment.text("2026-10-12").date(in: newYork))
        #expect(stats.biggestDay?.playCount == 88 && stats.longestStreakDays == 14)
    }

    @Test func totalTimePrefersThePublishedKey() throws {
        let stats = try stats(
            #"{"estimatedTimeFromSongLengthsMilliseconds":120000,"estimatedTimeMilliseconds":600000}"#, period: .week
        )
        #expect(stats.estimatedTime == 120)
    }

    @Test func statsReadTheLegacyShape() throws {
        let stats = try stats(Self.yearJSON, period: .year, year: 2026)
        #expect(stats.period == .year)
        #expect(stats.year == 2026)
        #expect(stats.playCount == 1_204)
        #expect(stats.activeDays == 210)
        #expect(stats.uniqueSongs == 380)
        #expect(stats.uniqueArtists == 120)
        #expect(stats.estimatedTime == 266_400)
        #expect(stats.observedSince == Date(timeIntervalSince1970: 1_709_251_200))
        let firstPlay = try #require(stats.firstPlayAt)
        #expect(abs(firstPlay.timeIntervalSince1970 - 1_709_402_645.25) < 0.001)
        #expect(stats.coverage == 1)
        #expect(stats.shortPlayCount == 42)
        #expect(stats.newArtistCount == 31)
        #expect(stats.longestStreakDays == 14)

        // A song without a title is left out rather than failing the list.
        #expect(stats.topSongs.map(\.title) == ["Harbor Lights", "Untitled B-side"])
        let song = try #require(stats.topSongs.first)
        #expect(song.id == "song-1")
        #expect(song.albumId == "album-1")
        #expect(song.playCount == 87)
        #expect(
            song.artworkURL
                == URL(string: "https://music.example.test/jellyfin/allstarr/v1/me/stats/art?kind=song&id=song-1"))
        #expect(stats.topSongs.last?.playCount == 0)

        #expect(stats.topArtists.first?.name == "The Tidelines")
        #expect(stats.topArtists.first?.id == "artist-1")
        // Artwork off the server isn't fetched with the listener's credentials.
        #expect(stats.topAlbums.first?.title == "Tidewater")
        #expect(stats.topAlbums.first?.artworkURL == nil)
        #expect(stats.topGenres.map(\.name) == ["indie pop", "dream pop"])
        #expect(stats.topGenres.last?.playCount == nil)
        #expect(stats.newArtists.first?.firstPlayAt != nil)

        // Months are the start of the month where the listener is.
        #expect(stats.timelineUnit == .month)
        #expect(stats.timeline.map(\.playCount) == [80, 95])
        #expect(stats.timeline.first?.start == Date(timeIntervalSince1970: 1_767_243_600))
        #expect(stats.byHour.count == 24)
        #expect(stats.peakHour == 18)
        #expect(stats.biggestDay?.playCount == 88)
        #expect(stats.biggestDay?.start == Date(timeIntervalSince1970: 1_791_777_600))
    }

    @Test func statsReadOtherSpellings() throws {
        let stats = try stats(Self.lenientJSON, period: .week)
        #expect(stats.year == nil)
        #expect(stats.playCount == 57)
        #expect(stats.estimatedTime == 600)
        #expect(stats.activeDays == nil)
        #expect(stats.timelineUnit == .day)
        #expect(stats.timeline.map(\.playCount) == [7, 0])
        #expect(stats.timeline.first?.start == Date(timeIntervalSince1970: 1_793_595_600))
        #expect(stats.byHour.count == 24)
        #expect(stats.byHour[21] == 5)
        #expect(stats.byHour[7] == 2)
        #expect(stats.longestStreakDays == 3)
        let artist = try #require(stats.topArtists.first)
        #expect(artist.id == "42")
        #expect(artist.name == "Marlowe Kane")
        #expect(artist.playCount == 9)
        #expect(stats.topSongs.isEmpty)
    }

    @Test func statsSurviveTheResponseCache() throws {
        let stats = try stats(Self.yearJSON, period: .year, year: 2026)
        let restored = try JSONDecoder().decode(ListeningStats.self, from: JSONEncoder().encode(stats))
        #expect(restored == stats)
    }

    @Test(arguments: ["null", "true", "\"unreadable\"", "[]"])
    func unreadableHourlyCountsKeepTheirPosition(entry: String) throws {
        let stats = try stats("{\"byHour\":[0,\(entry),5]}", period: .week)

        #expect(stats.byHour.count == 24)
        #expect(Array(stats.byHour.prefix(3)) == [0, 0, 5])
        #expect(stats.peakHour == 2)
    }

    @Test func tasteReadsBothLayers() throws {
        let answer = try JSONDecoder().decode(ListeningTasteAnswer.self, from: Data(Self.tasteJSON.utf8))
        let taste = answer.taste(connection: connection)
        #expect(taste.lately.tags.map(\.name) == ["dream pop", "shoegaze"])
        // Strengths stay within 0 to 100.
        #expect(taste.lately.tags.last?.strength == 100)
        #expect(taste.lately.artists.first?.id == "artist-9")
        #expect(taste.usually.tags.first?.strength == 90)
        #expect(taste.usually.artists.isEmpty)
        #expect(taste.latelyWeight == 0.35)
        #expect(!taste.isPaused)
        #expect(taste.usesImportedHistory == true)
        #expect(taste.nudges.map(\.direction) == [.less, .more])
        #expect(!taste.isEmpty)
    }

    @Test func tasteReadsThePublishedSchema() throws {
        let answer = try JSONDecoder().decode(
            ListeningTasteAnswer.self,
            from: Data(
                #"""
                {
                  "lately": {
                    "tags": [{"name":"dream pop","strength":82}],
                    "artists": [{"name":"Low Hum","strength":64}]
                  },
                  "usually": {
                    "tags": [{"name":"indie pop","strength":90}],
                    "artists": [{"name":"The Tidelines","strength":75}]
                  },
                  "latelyWeight": 0.35,
                  "paused": true,
                  "useImportedHistory": false,
                  "nudges": [
                    {"kind":"tag","name":"jazz","mode":"boost","expiresAt":"2026-12-01T00:00:00Z"},
                    {"kind":"artist","name":"Marlowe Kane","mode":"avoid","expiresAt":null}
                  ]
                }
                """#.utf8))
        let taste = answer.taste(connection: connection)

        #expect(taste.lately.tags == [.init(name: "dream pop", strength: 82)])
        #expect(taste.lately.artists == [.init(name: "Low Hum", strength: 64)])
        #expect(taste.usually.tags == [.init(name: "indie pop", strength: 90)])
        #expect(taste.usually.artists == [.init(name: "The Tidelines", strength: 75)])
        #expect(taste.latelyWeight == 0.35 && taste.isPaused && taste.usesImportedHistory == false)
        #expect(
            taste.nudges == [
                .init(name: "jazz", kind: "tag", direction: .more),
                .init(name: "Marlowe Kane", kind: "artist", direction: .less),
            ])
        #expect(answer.nudges.first?.expiresAt == .text("2026-12-01T00:00:00Z"))
        #expect(answer.nudges.last?.expiresAt == nil)
    }

    @Test func soundReadsTraitsAndTempo() throws {
        let answer = try JSONDecoder().decode(ListeningSoundAnswer.self, from: Data(Self.soundJSON.utf8))
        let sound = answer.sound()
        #expect(sound.isReady)
        #expect(sound.traits.map(\.lean) == [.above, .below, .even])
        #expect(sound.traits.first?.difference == 0.12)
        #expect(sound.tempo == 122.4)
        #expect(sound.libraryTempo == 116)
        #expect(sound.songCount == 340)
        #expect(sound.librarySongCount == 12_000)
        #expect(sound.requiredSongCount == ListeningSound.defaultRequiredSongCount)
    }

    @Test func soundReadsThePublishedSchemaAndSignedLean() throws {
        let answer = try JSONDecoder().decode(
            ListeningSoundAnswer.self,
            from: Data(
                #"""
                {
                  "songs": 340,
                  "skippedSongs": 7,
                  "librarySongs": 12000,
                  "traits": [
                    {"name":"Energetic","difference":12,"lean":1},
                    {"name":"Melancholy","difference":8,"lean":-1},
                    {"name":"Relaxed","difference":6,"lean":0},
                    {"name":"Acoustic","difference":-3,"lean":null}
                  ],
                  "tempo": 122,
                  "libraryTempo": 116,
                  "at": "2026-11-09T12:00:00Z"
                }
                """#.utf8))
        let sound = answer.sound()

        #expect(sound.isReady)
        #expect(sound.songCount == 340 && sound.librarySongCount == 12_000)
        #expect(answer.skippedSongCount == 7)
        #expect(answer.at == .text("2026-11-09T12:00:00Z"))
        #expect(sound.tempo == 122 && sound.libraryTempo == 116)
        #expect(sound.traits.map(\.name) == ["Energetic", "Melancholy", "Relaxed", "Acoustic"])
        #expect(sound.traits.map(\.difference) == [12, 8, 6, -3])
        #expect(sound.traits.map(\.lean) == [.above, .below, .even, .below])
    }

    /// The server takes a period or a calendar year and refuses both together: "This year" asked for
    /// `period=year&year=2026` and got a 400.
    @Test func statsAskForAPeriodOrAYearNeverBoth() async throws {
        let queries = Mutex<[[String: String]]>([])
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            #expect(url.path(percentEncoded: false) == "/allstarr/v1/me/stats")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            queries.withLock { $0.append(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })) }
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                ))
            return (response, Data(#"{"playCount":3}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let listening = AllstarrListening(
            connection: JellyfinConnection(
                baseURL: server.address, authorization: connection.authorization,
                deviceId: connection.deviceId, userId: connection.userId, isAllstarr: true
            ),
            capabilities: .init(serverVersion: "2", apiVersion: 2, features: ["stats": true]), session: server.session
        )

        let year = try #require(await listening.stats(.year, year: 2026, timeZone: newYork))
        _ = try await listening.stats(.month, timeZone: newYork)
        _ = try await listening.stats(.year, timeZone: newYork)

        #expect(year.playCount == 3 && year.period == .year && year.year == 2026)
        let sent = queries.withLock { $0 }
        #expect(
            sent == [
                ["year": "2026", "timeZoneId": "America/New_York"],
                ["period": "30d", "timeZoneId": "America/New_York"],
                ["period": "year", "timeZoneId": "America/New_York"],
            ])
    }

    @Test func soundNotFoundMeansKeepListeningWithoutRetrying() async throws {
        let requests = Mutex(0)
        let server = ServerTestSession { request in
            requests.withLock { $0 += 1 }
            #expect(request.url?.path(percentEncoded: false) == "/allstarr/v1/me/sound")
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 404, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                ))
            return (response, Data(#"{"code":"not_found","error":"Not enough songs."}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let listening = AllstarrListening(
            connection: JellyfinConnection(
                baseURL: server.address, authorization: connection.authorization,
                deviceId: connection.deviceId, userId: connection.userId, isAllstarr: true
            ),
            capabilities: .init(serverVersion: "2", apiVersion: 2, features: ["taste": true, "sound": true]),
            session: server.session
        )

        let sound = try await listening.sound()

        #expect(sound == .needsListening)
        let count = requests.withLock { $0 }
        #expect(count == 1)
    }

    /// Stats, taste and sound are read only where the server announces them: one that doesn't, or turns them off, is
    /// asked nothing, and the pages show them as unavailable.
    @Test func listeningWithoutItsFeaturesAsksNothing() async throws {
        let server = ServerTestSession { request in
            Issue.record("asked \(request.url?.path(percentEncoded: false) ?? "")")
            throw URLError(.badURL)
        }
        defer { withExtendedLifetime(server) {} }
        let listening = AllstarrListening(
            connection: JellyfinConnection(
                baseURL: server.address, authorization: connection.authorization,
                deviceId: connection.deviceId, userId: connection.userId, isAllstarr: true
            ),
            capabilities: .init(
                serverVersion: "2", apiVersion: 2, features: ["stats": false, "taste": false, "mixes": true]),
            session: server.session
        )

        #expect(!listening.supportsStats && !listening.supportsTaste && !listening.supportsSound)
        #expect(try await listening.stats(.month, timeZone: newYork) == nil)
        #expect(try await listening.taste() == nil)
        #expect(try await listening.sound() == nil)
    }

    @Test(arguments: [204, 404])
    func absentArtworkIsNotTransient(status: Int) async throws {
        let response = try #require(
            HTTPURLResponse(
                url: connection.baseURL.appending(path: "allstarr/v1/me/stats/art"), statusCode: status,
                httpVersion: "HTTP/1.1", headerFields: [:]
            ))
        #expect(!NetworkRetryPolicy.isTransient(status: status))
        let requests = Mutex(0)
        let (_, answer) = try await NetworkRetryPolicy.standard.run(sleep: { _ in
            Issue.record("Missing artwork must not wait for a retry")
        }) { _ in
            requests.withLock { $0 += 1 }
            return NetworkRetryPolicy.outcome(Data(), response)
        }
        #expect((answer as? HTTPURLResponse)?.statusCode == status)
        let count = requests.withLock { $0 }
        #expect(count == 1)
    }

    @Test func soundWaitsForEnoughFinishedSongs() throws {
        let answer = try JSONDecoder().decode(
            ListeningSoundAnswer.self, from: Data(#"{"traits": [], "songCount": 12, "requiredSongCount": 20}"#.utf8)
        )
        let sound = answer.sound()
        #expect(!sound.isReady)
        #expect(sound.songCount == 12)
        #expect(sound.requiredSongCount == 20)
    }

    @Test func timesReadOffsetsAndEpochs() {
        #expect(
            ListeningMoment.text("2026-11-09T10:00:00+05:00").date(in: .gmt)
                == Date(timeIntervalSince1970: 1_794_200_400))
        #expect(ListeningMoment.number(1_794_200_400_000).date(in: .gmt) == Date(timeIntervalSince1970: 1_794_200_400))
        #expect(ListeningMoment.number(1_794_200_400).date(in: .gmt) == Date(timeIntervalSince1970: 1_794_200_400))
        #expect(ListeningMoment.text("2026-02-30").date(in: .gmt) == nil)
    }

    private func stats(_ json: String, period: ListeningPeriod, year: Int? = nil) throws -> ListeningStats {
        let answer = try JSONDecoder().decode(ListeningStatsAnswer.self, from: Data(json.utf8))
        return answer.stats(period: period, year: year, timeZone: newYork, connection: connection)
    }

    private static let publishedStatsJSON = #"""
        {
          "period": {"from":"2026-01-01T05:00:00Z","to":"2027-01-01T05:00:00Z","timeZoneId":"America/New_York"},
          "playCount": 1204,
          "activeDays": 210,
          "importedCount": 17,
          "observedSince": "2024-03-01T00:00:00Z",
          "estimatedTimeFromSongLengthsMilliseconds": 266400000,
          "coverage": {"unknownSongIdentityCount":3,"unknownDurationCount":5},
          "topSongs": [
            {"title":"Harbor Lights","artist":"The Tidelines","album":"Tidewater","playCount":87,
             "artworkUrl":"/allstarr/v1/me/stats/art?kind=song&title=Harbor%20Lights"},
            {"title":"Untitled B-side","artist":"Low Hum","album":null,"playCount":4,"artworkUrl":null}
          ],
          "topArtists": [
            {"name":"The Tidelines","playCount":312,"artworkUrl":"/allstarr/v1/me/stats/art?kind=artist&name=The%20Tidelines"}
          ],
          "topAlbums": [
            {"title":"Tidewater","artist":"The Tidelines","playCount":140,"artworkUrl":"/allstarr/v1/me/stats/art?kind=album&title=Tidewater"}
          ],
          "shortPlayCount": 42,
          "firstPlayAt": "2024-03-02T18:04:05.250Z",
          "uniqueSongs": 380,
          "uniqueArtists": 120,
          "timelineUnit": "month",
          "timeline": [{"key":"2026-01","plays":80},{"key":"2026-02","plays":95}],
          "byHour": [0,0,0,0,0,0,1,4,9,12,10,8,7,9,11,14,18,25,30,22,15,9,4,1],
          "biggestDay": {"key":"2026-10-12","plays":88},
          "longestStreakDays": 14,
          "topGenres": [{"genre":"indie pop","plays":400},{"genre":"dream pop","plays":200}],
          "newArtistCount": 31,
          "newArtists": [{"name":"Low Hum","playCount":12,"artworkUrl":null}]
        }
        """#

    private static let yearJSON = #"""
        {
          "period": "year",
          "year": 2026,
          "timeZoneId": "America/New_York",
          "playCount": 1204,
          "activeDays": 210,
          "uniqueSongs": 380,
          "uniqueArtists": 120,
          "estimatedTimeMilliseconds": 266400000,
          "firstPlayAt": "2024-03-02T18:04:05.250Z",
          "observedSince": "2024-03-01T00:00:00Z",
          "coverage": 1,
          "importedCount": 0,
          "shortPlayCount": 42,
          "topSongs": [
            {
              "id": "song-1", "title": "Harbor Lights", "artist": "The Tidelines", "artistId": "artist-1",
              "album": "Tidewater", "albumId": "album-1", "playCount": 87,
              "artworkUrl": "/allstarr/v1/me/stats/art?kind=song&id=song-1"
            },
            { "title": "Untitled B-side" },
            { "playCount": 3 }
          ],
          "topArtists": [
            { "id": "artist-1", "name": "The Tidelines", "playCount": 312, "artworkUrl": "/allstarr/v1/me/stats/art?kind=artist&id=artist-1" }
          ],
          "topAlbums": [
            { "id": "album-1", "title": "Tidewater", "artist": "The Tidelines", "playCount": 140, "artworkUrl": "https://elsewhere.example.test/art.jpg" }
          ],
          "topGenres": [ { "name": "indie pop", "playCount": 400 }, "dream pop" ],
          "newArtists": [ { "id": "artist-9", "name": "Low Hum", "playCount": 12, "firstPlayAt": "2026-06-01T12:00:00Z" } ],
          "newArtistCount": 31,
          "timeline": [ { "date": "2026-01", "playCount": 80 }, { "date": "2026-02", "playCount": 95 } ],
          "byHour": [0, 0, 0, 0, 0, 0, 1, 4, 9, 12, 10, 8, 7, 9, 11, 14, 18, 25, 30, 22, 15, 9, 4, 1],
          "biggestDay": { "date": "2026-10-12", "playCount": 88 },
          "longestStreakDays": 14
        }
        """#

    private static let lenientJSON = #"""
        {
          "playCount": "57",
          "estimatedTimeMilliseconds": 600000.0,
          "timeline": {
            "unit": "day",
            "buckets": [ { "day": "2026-11-02", "plays": 7 }, { "day": "2026-11-03", "plays": 0 }, { "unreadable": true } ]
          },
          "byHour": [ { "hour": 21, "count": 5 }, { "hour": 7, "count": 2 } ],
          "longestStreak": { "days": 3 },
          "topArtists": [ { "artistId": 42, "artistName": "Marlowe Kane", "plays": 9 } ]
        }
        """#

    private static let tasteJSON = #"""
        {
          "lately": {
            "tags": [ { "name": "dream pop", "strength": 82 }, { "name": "shoegaze", "strength": 140 } ],
            "artists": [ { "name": "Low Hum", "strength": 64, "artistId": "artist-9" } ]
          },
          "usually": { "tags": [ { "name": "indie pop", "strength": 90 } ], "artists": [] },
          "latelyWeight": 35,
          "paused": false,
          "useImportedHistory": true,
          "nudges": [
            { "kind": "tag", "name": "jazz", "direction": "less" },
            { "kind": "artist", "name": "Marlowe Kane", "weight": 0.5 }
          ]
        }
        """#

    private static let soundJSON = #"""
        {
          "traits": [
            { "name": "Energetic", "difference": 0.12, "lean": "above" },
            { "name": "Melancholy", "difference": -0.08 },
            { "name": "Relaxed", "difference": 0, "lean": "same" }
          ],
          "tempo": 122.4,
          "libraryTempo": { "bpm": 116 },
          "songCount": 340,
          "librarySongCount": 12000
        }
        """#
}
