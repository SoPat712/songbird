import DesignSystem
import Foundation
import Testing

struct ArtworkStandInTests {
    /// Allstarr sends a service's mark as the picture where the service has no cover, for apps that draw nothing;
    /// asked with `standin=0` it answers 404 and Songbird draws its own mark.
    @Test func anAllstarrServersItemPicturesAreAskedWithoutItsStandIn() throws {
        let server = try #require(URL(string: "https://music.example.com/base/"))
        let allstarr = ArtworkAuthorization(serverURL: server, headers: [:], asksWithoutStandIns: true)
        let cover = try #require(
            URL(string: "https://music.example.com/base/Items/abc/Images/Primary?fillWidth=600&quality=90&tag=t1"))
        let asked = allstarr.asked(cover)
        #expect(
            asked.absoluteString
                == "https://music.example.com/base/Items/abc/Images/Primary?standin=0&fillWidth=600&quality=90&tag=t1")
        #expect(allstarr.asked(asked) == asked)
        let bare = try #require(URL(string: "https://music.example.com/base/Items/abc/Images/Primary"))
        #expect(allstarr.asked(bare).query() == "standin=0")

        // Its own artwork routes, another host's pictures and a plain Jellyfin server's are asked as they are.
        let own = try #require(URL(string: "https://music.example.com/base/allstarr/v1/artwork/x?w=300"))
        #expect(allstarr.asked(own) == own)
        let elsewhere = try #require(URL(string: "https://cdn.example.net/Items/abc/Images/Primary?fillWidth=600"))
        #expect(allstarr.asked(elsewhere) == elsewhere)
        #expect(ArtworkAuthorization(serverURL: server, headers: [:]).asked(cover) == cover)
    }
}
