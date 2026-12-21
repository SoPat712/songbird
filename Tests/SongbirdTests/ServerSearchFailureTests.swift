import Foundation
import ServerKit
import Testing

struct ServerSearchFailureTests {
    @Test(arguments: [URLError.Code.notConnectedToInternet, .cannotFindHost, .timedOut, .cannotConnectToHost])
    func aPhoneWithNoConnectionIsNeverToldToGiveUpHTTPS(code: URLError.Code) throws {
        let address = try #require(URL(string: "https://music.example.com"))
        let cause = ServerSearchFailure.cause(of: code, address: address, hasNetwork: false)
        #expect(cause == .offline)
        #expect(!cause.offersInsecureHTTP)
    }

    @Test func onlyAConnectionHTTPSItselfFailedOffersTheInsecureOne() throws {
        let address = try #require(URL(string: "https://music.example.com"))
        func cause(_ code: URLError.Code) -> ServerSearchFailure {
            ServerSearchFailure.cause(of: code, address: address, hasNetwork: true)
        }
        #expect(cause(.timedOut) == .noAnswer)
        #expect(cause(.cannotFindHost) == .unknownHost)
        #expect(cause(.secureConnectionFailed).offersInsecureHTTP)
        #expect(cause(.cannotConnectToHost).offersInsecureHTTP)
        #expect(!ServerSearchFailure.answered(status: 503).offersInsecureHTTP)
    }

    @Test func aHomeAddressRefusedOnAConnectedPhoneIsTheLocalNetworkSetting() throws {
        let home = try #require(URL(string: "http://192.168.1.20:8096"))
        let away = try #require(URL(string: "https://music.example.com"))
        #expect(
            ServerSearchFailure.cause(of: .notConnectedToInternet, address: home, hasNetwork: true)
                == .localNetworkDenied)
        #expect(
            ServerSearchFailure.cause(of: .notConnectedToInternet, address: away, hasNetwork: true) == .offline)
    }
}

struct SignInFailureTests {
    @Test func onlyTheServerBlamesThePassword() {
        #expect(
            SignInFailure.message(for: ServerError.wrongCredentials)
                == ServerError.wrongCredentials.localizedDescription)
        #expect(
            SignInFailure.message(for: URLError(.networkConnectionLost)) == ServerError.unreachable.localizedDescription
        )
        #expect(
            SignInFailure.message(for: URLError(.badServerResponse)) == ServerError.serverProblem.localizedDescription)
    }

    @Test func aRefusedKeyIsNotCalledAPassword() {
        #expect(!SignInFailure.message(for: ServerError.wrongCredentials, usesAPIKey: true).contains("password"))
    }
}
