import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

struct ServerProbeCandidateTests {
    @Test func remoteBareHostTriesHTTPSOnly() {
        let urls = ServerProbe.candidates(for: "  jfm.example.com/ ").map(\.absoluteString)
        #expect(urls == ["https://jfm.example.com"])
    }

    @Test func hostWithPortSkipsDefaultPort() {
        let urls = ServerProbe.candidates(for: "192.168.1.20:8096").map(\.absoluteString)
        #expect(urls == ["https://192.168.1.20:8096", "http://192.168.1.20:8096"])
    }

    @Test func fullURLIsUsedAsIs() {
        let urls = ServerProbe.candidates(for: "http://music.local:8096/jellyfin").map(\.absoluteString)
        #expect(urls == ["http://music.local:8096/jellyfin"])
    }

    @Test func emptyInputHasNoCandidates() {
        #expect(ServerProbe.candidates(for: "   ").isEmpty)
    }
}

struct ClientIdentityTests {
    let identity = ClientIdentity(version: "0.1.0", deviceName: "Alex's \"iPhone\"", deviceId: "DEVICE-1")

    @Test func headerWithoutToken() {
        #expect(
            identity.authorizationHeader(token: nil)
                == #"MediaBrowser Client="Songbird", Device="Alex's 'iPhone'", DeviceId="DEVICE-1", Version="0.1.0""#)
    }

    @Test func headerWithToken() {
        #expect(identity.authorizationHeader(token: "t0k").hasSuffix(#", Token="t0k""#))
    }

    @Test func deviceIdIsStablePerInstall() throws {
        let defaults = try #require(UserDefaults(suiteName: "songbird.tests.\(UUID().uuidString)"))
        let first = ClientIdentity.persistentDeviceId(defaults: defaults)
        #expect(ClientIdentity.persistentDeviceId(defaults: defaults) == first)
    }
}

struct InMemoryTokenStoreTests {
    @Test func storesAndRemovesTokens() throws {
        let store = InMemoryTokenStore()
        let id = UUID()
        try store.setToken("secret", for: id)
        #expect(try store.token(for: id) == "secret")
        try store.removeToken(for: id)
        #expect(try store.token(for: id) == nil)
    }
}
