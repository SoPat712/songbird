import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import WatchLink

/// Covers for the Watch's rows: fetched from the iPhone once, decoded off the main actor, and kept in memory
/// with a small cap.
@MainActor
final class WatchArtwork {
    struct Key: Hashable, Sendable {
        let url: String
        let pixels: Int
    }

    private let source: any WatchMusicSource
    private var images: [Key: CGImage] = [:]
    /// Oldest first; the first out when the cap is reached.
    private var stored: [Key] = []
    private var loads: [Key: Task<CGImage?, Never>] = [:]
    private static let limit = 48

    init(source: any WatchMusicSource) {
        self.source = source
    }

    func image(for key: Key) -> CGImage? {
        images[key]
    }

    func load(_ key: Key) async -> CGImage? {
        if let image = images[key] { return image }
        if let load = loads[key] { return await load.value }
        let source = source
        let load = Task<CGImage?, Never> {
            guard let data = try? await source.artwork(key.url, pixels: key.pixels) else { return nil }
            return await Task.detached(priority: .userInitiated) { Self.decode(data) }.value
        }
        loads[key] = load
        let image = await load.value
        loads[key] = nil
        if let image, images[key] == nil {
            images[key] = image
            stored.append(key)
            if stored.count > Self.limit { images[stored.removeFirst()] = nil }
        }
        return image
    }

    private nonisolated static func decode(_ data: Data) -> CGImage? {
        guard
            let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

/// A rounded cover; a dim square while it loads, and a music note only when there's no art.
struct CoverView: View {
    let url: String?
    var size: CGFloat = 32
    var pixels = WatchLink.rowArtworkPixels
    /// Smaller where there isn't room, as on Now Playing on the smallest Watches.
    var canShrink = false
    @Environment(WatchModel.self) private var model
    @State private var loaded: CGImage?
    @State private var isMissing = false
    /// Raised when the iPhone comes back in reach, to ask again for a cover that didn't come.
    @State private var attempt = 0

    private struct Load: Hashable {
        let key: WatchArtwork.Key?
        let attempt: Int
    }

    var body: some View {
        let key = url.map { WatchArtwork.Key(url: $0, pixels: pixels) }
        let shape = RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
        shape.fill(.white.opacity(0.12)).overlay {
            if let image = loaded ?? key.flatMap(model.artwork.image(for:)) {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .scaledToFill()
            } else if key == nil || isMissing {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.4))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: canShrink ? 0 : size, maxWidth: size, minHeight: canShrink ? 0 : size, maxHeight: size)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(shape)
        .task(id: Load(key: key, attempt: attempt)) {
            loaded = nil
            isMissing = false
            guard let key, model.artwork.image(for: key) == nil else { return }
            let image = await model.artwork.load(key)
            guard !Task.isCancelled else { return }
            loaded = image
            isMissing = image == nil
        }
        .onChange(of: model.isReachable) { _, reachable in
            if reachable, isMissing, key != nil { attempt += 1 }
        }
        .accessibilityHidden(true)
    }
}
