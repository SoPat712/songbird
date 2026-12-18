import Foundation
import ServerKit
import Testing

struct LyricsVersionLabelTests {
    @Test func multipleVersionsUseProviderLocalNumbers() {
        #expect(AllstarrLyricsVersionLabels.title(providerName: "LRCLIB", version: 2, count: 3) == "LRCLIB · 2 of 3")
        #expect(AllstarrLyricsVersionLabels.title(providerName: "lrc.red", version: 1, count: 1) == "lrc.red")
    }

    @Test(arguments: [250.0, 252.0, 254.0])
    func songLengthMatchesWithinTwoSeconds(duration: TimeInterval) {
        let label = AllstarrLyricsVersionLabels.detail(
            title: "Two Moons Over Ohio", album: "Night Drive", duration: duration, songDuration: 252
        )
        #expect(label.hasPrefix("Same length as your song · "))
    }

    @Test func differentRecordingsUseTheirTitleOrAlbumAndLength() {
        #expect(
            AllstarrLyricsVersionLabels.detail(
                title: "Two Moons Over Ohio (Live)", album: "Night Drive", duration: 271, songDuration: 252
            ) == "Two Moons Over Ohio (Live) · 4:31")
        #expect(
            AllstarrLyricsVersionLabels.detail(
                title: " ", album: "Night Drive (Live)", duration: 254.1, songDuration: 252
            ) == "Night Drive (Live) · 4:14")
    }

    @Test func missingMetadataDoesNotClaimAMatchingLength() {
        #expect(AllstarrLyricsVersionLabels.detail(title: nil, album: nil, duration: nil, songDuration: 252).isEmpty)
        #expect(
            AllstarrLyricsVersionLabels.detail(title: "Live", album: nil, duration: 271, songDuration: nil)
                == "Live · 4:31")
        #expect(
            AllstarrLyricsVersionLabels.detail(title: "Live", album: nil, duration: .infinity, songDuration: 252)
                == "Live")
        #expect(AllstarrLyricsVersionLabels.detail(title: nil, album: nil, duration: -1, songDuration: -1).isEmpty)
    }
}
