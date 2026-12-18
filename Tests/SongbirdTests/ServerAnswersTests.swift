import Foundation
import Testing

@testable import ServerKit

struct ServerAnswersTests {
    private func response(_ address: String, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: address)!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    }

    @Test func anAnswerStandsInForACheckOnlyForAWhile() {
        let answers = ServerAnswers()
        let server = URL(string: "https://music.example.com/jellyfin")!
        let start = ContinuousClock.now
        #expect(!answers.answered(server, within: .seconds(25), now: start))
        // Any answer counts, a refusal included: the server is there to refuse.
        answers.note(response("https://music.example.com/jellyfin/Items?limit=1", status: 401), at: start)
        #expect(answers.answered(server, within: .seconds(25), now: start + .seconds(24)))
        #expect(!answers.answered(server, within: .seconds(25), now: start + .seconds(26)))
    }

    @Test func aProxysErrorIsNoAnswerFromTheServer() {
        let answers = ServerAnswers()
        answers.note(response("https://music.example.com/System/Info/Public", status: 502))
        #expect(!answers.answered(URL(string: "https://music.example.com")!, within: .seconds(25)))
    }

    @Test func eachServerAnswersForItself() {
        let answers = ServerAnswers()
        answers.note(response("http://192.168.1.20:8096/Items", status: 200))
        #expect(answers.answered(URL(string: "http://192.168.1.20:8096/jellyfin")!, within: .seconds(25)))
        #expect(!answers.answered(URL(string: "http://192.168.1.20:4533")!, within: .seconds(25)))
        #expect(!answers.answered(URL(string: "https://192.168.1.20:8096")!, within: .seconds(25)))
        #expect(!answers.answered(URL(string: "http://192.168.1.21:8096")!, within: .seconds(25)))
    }
}
