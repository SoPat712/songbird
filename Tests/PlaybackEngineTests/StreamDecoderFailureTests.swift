import Foundation
import Testing

@testable import PlaybackEngine

struct StreamDecoderFailureTests {
    @Test func aDroppedDownloadSurfacesAsItselfRatherThanACoreAudioStatus() {
        #expect(throws: StreamCache.Failure.network("stall")) {
            try StreamDecoder(source: FailingBytes(failure: .network("stall")))
        }
    }

    private final class FailingBytes: ByteSource {
        let failure: StreamCache.Failure

        init(failure: StreamCache.Failure) { self.failure = failure }
        func length() throws -> Int64 { throw failure }
        func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int { throw failure }
    }
}
