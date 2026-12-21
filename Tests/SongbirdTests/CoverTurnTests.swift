import CoreGraphics
import Foundation
import Testing

#if canImport(DesignSystem)
@testable import DesignSystem

/// The player's cover turns in the next song's face with its picture ready.
@MainActor
struct CoverTurnTests {
    @Test func heldCoversOutlastTheMemoryCache() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        let pipeline = ArtworkPipeline(disk: ArtworkDiskCache(directory: nil, session: server.session))
        let size = CGSize(width: 64, height: 64)
        let previous = server.url("/Items/previous/Images/Primary")
        let next = server.url("/Items/next/Images/Primary")
        func request(_ url: URL) -> ArtworkImageRequest {
            ArtworkImageRequest(
                url: url, size: size, scale: 1, authorizationRevision: pipeline.requestRevision(for: url))
        }

        pipeline.hold([(url: previous, item: nil), (url: next, item: nil)], size: size, scale: 1)
        await pipeline.holdTask?.value
        pipeline.dropDecodedImages()
        #expect(pipeline.cachedImage(for: request(previous)) != nil)
        #expect(pipeline.cachedImage(for: request(next)) != nil)

        // After a skip the old previous song is no longer a neighbour: it is let go, the other is not loaded again.
        pipeline.hold([(url: next, item: nil)], size: size, scale: 1)
        await pipeline.holdTask?.value
        pipeline.dropDecodedImages()
        #expect(pipeline.cachedImage(for: request(previous)) == nil)
        #expect(pipeline.cachedImage(for: request(next)) != nil)
        #expect(server.requests.count == 2)
    }

    @Test func heldCoversAreDecodedAtTheSizeTheCoverAsks() async throws {
        let server = ArtworkTestServer { _ in .image }
        defer { server.close() }
        let pipeline = ArtworkPipeline(disk: ArtworkDiskCache(directory: nil, session: server.session))
        let next = server.url("/Items/next/Images/Primary")
        pipeline.hold([(url: next, item: nil)], size: CGSize(width: 340, height: 340), scale: 3)
        await pipeline.holdTask?.value
        pipeline.dropDecodedImages()
        let revision = pipeline.requestRevision(for: next)
        let cover = ArtworkImageRequest(
            url: next, size: CGSize(width: 340, height: 340), scale: 3, authorizationRevision: revision)
        let thumbnail = ArtworkImageRequest(
            url: next, size: CGSize(width: 40, height: 40), scale: 3, authorizationRevision: revision)
        #expect(pipeline.cachedImage(for: cover) != nil)
        #expect(pipeline.cachedImage(for: thumbnail) == nil)
    }
}
#endif
