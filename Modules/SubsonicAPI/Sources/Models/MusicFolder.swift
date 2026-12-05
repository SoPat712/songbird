// MusicFolder.swift — SwiftSonic
//
// Data model for a server-side music library folder, returned by getMusicFolders.

import Foundation

/// A top-level music library folder on the server.
///
/// Returned by ``SwiftSonicClient/getMusicFolders()``.
public struct MusicFolder: Codable, Sendable, Identifiable {
    /// The unique identifier for this music folder.
    public let id: String

    /// The display name of the music folder.
    public let name: String?

    public init(id: String, name: String?) {
        self.id = id
        self.name = name
    }

    /// Songbird's change to SwiftSonic: the Subsonic API sends a music folder's id as a number (Navidrome answers
    /// `{"id":1,"name":"Music Library"}`), OpenSubsonic servers may send a string. Read as text only, the whole
    /// answer failed to decode, and the app took a server whose folders it couldn't read for one it couldn't reach.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let number = try? container.decode(Int.self, forKey: .id) {
            id = String(number)
        } else {
            id = try container.decode(String.self, forKey: .id)
        }
        name = try container.decodeIfPresent(String.self, forKey: .name)
    }
}
