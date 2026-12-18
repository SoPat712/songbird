import Foundation
import SongbirdModels

/// How much music the listener's own libraries hold (`GET /allstarr/v1/library/size`, session feature
/// `librarySize`), for saying what downloading all of it would take. Only the libraries chosen in the listener's
/// preferences count.
public struct AllstarrLibrarySize: Decodable, Equatable, Sendable {
    static let path = "allstarr/v1/library/size"

    /// Songs in the library.
    public var tracks: Int
    /// Their playing time added up, in milliseconds.
    public var durationMs: Int64
    /// The size of the files as they are, added up over `sizedTracks` songs.
    public var bytes: Int64
    /// Songs the media server gives a file size for; the rest are missing from `bytes`.
    public var sizedTracks: Int

    public init(tracks: Int, durationMs: Int64, bytes: Int64, sizedTracks: Int) {
        self.tracks = tracks
        self.durationMs = durationMs
        self.bytes = bytes
        self.sizedTracks = sizedTracks
    }

    /// Reads the totals. The first read of a large library takes the server a few seconds; it keeps the answer for
    /// half an hour.
    public static func read(
        connection: JellyfinConnection, session: URLSession = .api
    ) async throws -> AllstarrLibrarySize {
        try await AllstarrJSONClient(connection: connection, session: session).get(path, as: AllstarrLibrarySize.self)
    }
}
