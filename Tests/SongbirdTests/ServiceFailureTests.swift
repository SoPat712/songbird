import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

@testable import ServerKit

struct ServiceFailureTests {
    /// A 5xx for a service's item is the service's own source failing, passed through by the server. The same
    /// status for a library item, a 404, or no answer at all is not.
    @Test(arguments: [
        ("ext-spotiflac-jiosaavn-artist-1550595", 502, true), ("ext-spotiflac-jiosaavn-album-playlist_1", 503, true),
        ("ext-deezer-album-1", 404, false), ("a0d80ba7fcb098194bdc43fdb47ae5a0", 502, false),
    ])
    func aServiceItemsServerErrorIsTheServices(itemID: String, status: Int, expected: Bool) {
        let error = ClientError(
            operationID: "getItems", operationInput: "", response: HTTPResponse(status: .init(code: status)),
            causeDescription: "Unexpected status", underlyingError: URLError(.badServerResponse)
        )
        #expect(ServiceFailure.isTheServices(error, itemID: itemID) == expected)
        #expect(!ServiceFailure.isTheServices(URLError(.notConnectedToInternet), itemID: "ext-deezer-artist-1"))
    }
}
