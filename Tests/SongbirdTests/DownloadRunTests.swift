import Testing

@Suite struct DownloadRunTests {
    @Test func countsTheSongsThatAreDone() {
        var run = DownloadRun()
        run.update(left: 10)
        #expect(run.fraction == 0)
        run.update(left: 4)
        #expect(run.fraction == 0.6)
    }

    @Test func songsQueuedMeanwhileMakeTheRunLonger() {
        var run = DownloadRun()
        run.update(left: 10)
        run.update(left: 5)
        run.update(left: 15)
        #expect(run.total == 20)
        #expect(run.fraction == 0.25)
    }

    @Test func anEmptyQueueEndsTheRun() {
        var run = DownloadRun()
        run.update(left: 3)
        run.update(left: 0)
        #expect(run == DownloadRun())
        run.update(left: 2)
        #expect(run.fraction == 0)
    }
}
