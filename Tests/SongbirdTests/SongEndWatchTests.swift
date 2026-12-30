import Testing

struct SongEndWatchTests {
    @Test func theLastSecondsBeginFifteenBeforeTheEnd() {
        var end = SongEndWatch()
        end.update(position: 215, duration: 236)
        #expect(!end.isAlmostNear)
        end.update(position: 217, duration: 236)
        #expect(end.isAlmostNear && !end.isNear)
        end.update(position: 221, duration: 236)
        #expect(end.isNear)
    }

    @Test func aSongThatRunsPastItsLengthStaysNearItsEnd() {
        var end = SongEndWatch()
        end.update(position: 235.6, duration: 236)
        end.update(position: 236, duration: 236)
        #expect(end.isNear && end.isAlmostNear)
        end.update(position: 236.9, duration: 236)
        #expect(end.isNear && end.isAlmostNear)
    }

    @Test func theNextSongIsNotNearItsEndWhileTheClockStillStandsAtTheLastOnes() {
        var end = SongEndWatch()
        end.update(position: 235.6, duration: 236)
        end.songChanged()
        end.update(position: 236, duration: 158)
        #expect(!end.isNear && !end.isAlmostNear)
    }

    @Test func movingBackAndAnUnknownLengthEndIt() {
        var end = SongEndWatch()
        end.update(position: 230, duration: 236)
        end.update(position: 100, duration: 236)
        #expect(!end.isNear && !end.isAlmostNear)
        end.update(position: 230, duration: 236)
        end.update(position: 230, duration: nil)
        #expect(!end.isNear)
    }

    @Test func aShortSongHasItsLastQuarter() {
        var end = SongEndWatch()
        end.update(position: 5, duration: 8)
        #expect(!end.isNear)
        end.update(position: 6.5, duration: 8)
        #expect(end.isNear)
    }
}
