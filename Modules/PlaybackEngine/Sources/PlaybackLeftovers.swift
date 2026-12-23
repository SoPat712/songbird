import Foundation

/// Audio of songs that were playing or loading when iOS ended the app. Each stream deletes its own file when it closes,
/// so what is there at launch belongs to no one, and a few original files take hundreds of megabytes.
public enum PlaybackLeftovers {
    private static let prefixes = ["stream-", "transcode-", "prefetch-"]

    /// Removes them in the background. Call it before the first song opens: the list is made at once, and files of
    /// this launch aren't on it.
    @discardableResult
    public static func remove(in directory: URL = FileManager.default.temporaryDirectory) -> Task<Void, Never> {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let leftovers = files.filter { file in prefixes.contains { file.lastPathComponent.hasPrefix($0) } }
        return Task.detached(priority: .utility) {
            for file in leftovers { try? FileManager.default.removeItem(at: file) }
        }
    }
}
