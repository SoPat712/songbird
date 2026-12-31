import Foundation
import ServerKit
import SongbirdModels
import Testing

struct MusicFeatureVisibilityTests {
    @Test func unsupportedFeaturesLeaveNoSectionsOrControls() {
        let visibility = MusicFeatureVisibility(music: MusicServerCapabilities(), allstarr: nil)
        #expect(visibility.homeSections.isEmpty)
        #expect(!visibility.showsForYou)
        #expect(!visibility.showsLyrics)
        #expect(!visibility.showsLyricSearch)
        #expect(!visibility.showsSimilarAlbums)
        #expect(!visibility.showsRadio)
        #expect(!visibility.showsPlaylistPins)
        #expect(!visibility.showsPlaylistEditing)
        #expect(!visibility.showsMusicFolders)
    }

    @Test func nativeFeaturesDoNotRequireGatewayServices() {
        let visibility = MusicFeatureVisibility(
            music: MusicServerCapabilities(
                jumpBackIn: true, albumLists: true, homeAlbums: true, lyrics: true, similarTracks: true,
                playlistEditing: true, musicFolders: true
            ),
            allstarr: nil
        )
        #expect(visibility.homeSections == [.playNow, .jumpBackIn, .recentlyAdded, .mostPlayed])
        #expect(visibility.showsLyrics)
        #expect(visibility.showsRadio)
        #expect(visibility.showsPlaylistEditing)
        #expect(visibility.showsMusicFolders)
        #expect(!visibility.showsPlaylistPins)
        #expect(!visibility.showsSimilarAlbums)
        #expect(!visibility.showsForYou)
        #expect(!visibility.showsLyricSearch)
    }

    @Test func lrclibBringsLyricsToAServerWithoutAny() {
        let visibility = MusicFeatureVisibility(music: MusicServerCapabilities(), allstarr: nil, usesLrclib: true)
        #expect(visibility.showsLyrics)
        #expect(!visibility.showsLyricSearch)
    }

    @Test func gatewayFlagsCannotEnableUnsupportedNativeFeatures() {
        let gateway = AllstarrCapabilities(
            serverVersion: "1", apiVersion: 1,
            features: ["mixes": true, "lyricsSearch": true]
        )
        let visibility = MusicFeatureVisibility(music: MusicServerCapabilities(), allstarr: gateway)
        #expect(visibility.homeSections.isEmpty)
        #expect(!visibility.showsForYou)
        #expect(!visibility.showsLyricSearch)
    }

    @Test func gatewayFlagsControlItsOptionalSectionsIndependently() {
        let gateway = AllstarrCapabilities(
            serverVersion: "1", apiVersion: 1,
            features: ["releases": true, "lyricsSearch": true]
        )
        let visibility = MusicFeatureVisibility(
            music: MusicServerCapabilities(recentPlays: true, lyrics: true), allstarr: gateway
        )
        #expect(visibility.homeSections == [.playNow, .recentlyPlayed, .releases])
        #expect(visibility.showsForYou)
        #expect(visibility.showsLyricSearch)
        #expect(!visibility.showsPlaylistPins)
    }

    @Test func offlineHomeKeepsTheLastAccountFeatureSnapshot() {
        let source = HomeSourceID(
            accountID: UUID(), musicConnection: nil,
            musicCapabilities: MusicServerCapabilities(jumpBackIn: true)
        )
        #expect(source.address == nil)
        #expect(source.visibleSections == [.playNow, .jumpBackIn])
    }

    @MainActor
    @Test func homeWithoutOptionalSectionsFinishesWithoutARequestOrError() async throws {
        let address = try #require(URL(string: "https://music.example.test"))
        let connection = JellyfinConnection(
            baseURL: address,
            authorization: "", deviceId: "visibility", userId: "listener", isAllstarr: false
        )
        let native = MusicAccountConnection(connection)
        let source = HomeSourceID(
            accountID: nil, musicConnection: native, musicCapabilities: MusicServerCapabilities()
        )
        let model = HomeModel(firstLoad: HomeFirstLoad())
        await model.load(musicConnection: native, source: source)
        #expect(model.loadingSections.isEmpty)
        #expect(!model.isLoading)
        #expect(!model.hasError)
    }
}
