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

/// The playing cover's own colors behind Now Playing and the lyrics, dark enough for white words. The cover is drawn
/// once at a few points' size and stretched, which costs nothing per frame; a blur would run on every one. The symbols
/// over it are white: the accent color is hard to read on an orange or a red cover.
struct WatchCoverColors: View {
    let url: String?
    @Environment(WatchModel.self) private var model
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var colors: CGImage?

    var body: some View {
        ZStack {
            Color.black
            if let colors, !isLuminanceReduced {
                Image(decorative: colors, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .saturation(1.25)
                    .overlay(
                        LinearGradient(
                            colors: [.black.opacity(0.35), .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
                    )
                    .id(url)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.5), value: colors == nil ? nil : url)
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else {
                colors = nil
                return
            }
            let cover = await model.artwork.load(WatchArtwork.Key(url: url, pixels: WatchLink.largeArtworkPixels))
            guard !Task.isCancelled else { return }
            colors = cover.flatMap(Self.small)
        }
    }

    /// Brings bright points down to one brightness, their color kept: a white cover left a gray the white words were
    /// hard to read on.
    private static func dim(_ context: CGContext, to limit: Double = 0.45) {
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return }
        for row in 0..<context.height {
            for column in 0..<context.width {
                let point = bytes + row * context.bytesPerRow + column * 4
                let brightness =
                    (0.2126 * Double(point[0]) + 0.7152 * Double(point[1]) + 0.0722 * Double(point[2])) / 255
                guard brightness > limit else { continue }
                for part in 0..<3 { point[part] = UInt8(Double(point[part]) * limit / brightness) }
            }
        }
    }

    private static func small(_ cover: CGImage) -> CGImage? {
        let side = 5
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(cover, in: CGRect(x: 0, y: 0, width: side, height: side))
        dim(context)
        return context.makeImage()
    }
}
