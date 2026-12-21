import Testing

@testable import ServerKit

struct JellyfinContainerTests {
    /// Jellyfin lists every name an MP4 family file goes by; other files have one.
    @Test func aListOfNamesReadsAsTheOneSongbirdPlays() {
        #expect(JellyfinLibrary.container("mov,mp4,m4a,3gp,3g2,mj2") == "m4a")
        #expect(JellyfinLibrary.container("mov,mp4") == "mp4")
        #expect(JellyfinLibrary.container("matroska,webm") == "matroska")
        #expect(JellyfinLibrary.container("flac") == "flac")
        #expect(JellyfinLibrary.container(nil) == nil)
        #expect(JellyfinLibrary.container("") == nil)
    }
}
