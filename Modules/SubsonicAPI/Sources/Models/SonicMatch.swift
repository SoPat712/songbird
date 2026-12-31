// SonicMatch.swift — SwiftSonic
//
// Model for a song that sounds like another, returned by getSonicSimilarTracks.
// Spec: https://opensubsonic.netlify.app/docs/responses/sonicmatch/

import Foundation

/// A song found by comparing how songs sound, with how close it comes.
///
/// Returned by ``SwiftSonicClient/getSonicSimilarTracks(id:count:)``.
public struct SonicMatch: Decodable, Sendable {
    /// The song that was found.
    public let entry: Song

    /// From `0.0`, the most different, to `1.0`, the same recording. Some servers send `-1` when they can't say.
    public let similarity: Double?
}
