import Foundation
import SongbirdModels

/// Provider icons saved between launches, so badges don't wait for the network.
actor ProviderIconStore {
    static let shared = ProviderIconStore()
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("ProviderIcons", isDirectory: true)

    func data(for key: String) -> Data? {
        guard let url = directory?.appendingPathComponent(key) else { return nil }
        return try? Data(contentsOf: url)
    }

    func store(_ data: Data, for key: String) {
        guard let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(key), options: .atomic)
        } catch {
            // A full or unavailable cache only costs the next launch a download.
        }
    }
}

struct ProviderIconKey: Hashable {
    let provider: AllstarrProvider
    let glyph: Bool
    let pixelSize: Int
}
