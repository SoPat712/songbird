import CoreGraphics
import Foundation
import Observation
import SongbirdModels

final class ArtworkDecodedImage: Sendable {
    let image: CGImage

    init(_ image: CGImage) {
        self.image = image
    }

    var byteCount: Int { image.bytesPerRow * image.height }
}

private final class ArtworkCachedPalette: Sendable {
    let palette: ArtworkPalette

    init(_ palette: ArtworkPalette) {
        self.palette = palette
    }
}

struct ArtworkImageRequest: Hashable, Sendable {
    let url: URL?
    let pixelSize: Int
    let authorizationRevision: UInt64

    init(url: URL?, size: CGSize, scale: CGFloat, authorizationRevision: UInt64 = 0) {
        self.url = url
        self.authorizationRevision = authorizationRevision
        let pixels = max(size.width, size.height) * scale
        pixelSize = pixels.isFinite && pixels > 0 ? Self.bucket(for: pixels) : 0
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.pixelSize == rhs.pixelSize, lhs.authorizationRevision == rhs.authorizationRevision else {
            return false
        }
        // Asked for each cover on a page whenever the page is laid out. Nearly always it is the very same address, which
        // needn't be taken apart.
        return lhs.url == rhs.url
            || lhs.url.map(ArtworkCacheIdentity.url(for:)) == rhs.url.map(ArtworkCacheIdentity.url(for:))
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(url.map(ArtworkCacheIdentity.url(for:)))
        hasher.combine(pixelSize)
        hasher.combine(authorizationRevision)
    }

    /// The sizes covers are decoded at.
    static let buckets = [64, 96, 128, 192, 256, 384, 512, 600, 768, 1_024, 1_200]

    static func bucket(for pixels: CGFloat) -> Int {
        buckets.first { CGFloat($0) >= pixels } ?? 1_200
    }
}

/// Shares artwork caches and the current account's per-request header lookup.
@MainActor
@Observable
public final class ArtworkPipeline {
    /// The artwork loader used by images and palettes throughout the app.
    public static let shared = ArtworkPipeline()

    /// Replaces the account's headers and transport permission; nil removes both.
    @ObservationIgnored public var authorizer: ArtworkAuthorization? {
        didSet { authorizationRevision &+= 1 }
    }

    private(set) var authorizationRevision: UInt64 = 0

    /// Moves when a cover on the server is found to have a newer version (`CoverVersions`). A view that reads a
    /// cover's address through `currentCover` in its body is asked again then.
    public private(set) var coverRevision: UInt64 = 0
    /// Moves when a picture itself changed on the server: one replaced another, or an item that had none got one.
    /// Pages whose tiles were loaded without a cover load again then (Home, For You).
    public private(set) var coverReplacements: UInt64 = 0

    private struct ImageKey: Hashable, Sendable {
        let url: URL
        let pixelSize: Int
        let authorizationRevision: UInt64

        init(url: URL, pixelSize: Int, authorizationRevision: UInt64) {
            self.url = ArtworkCacheIdentity.url(for: url)
            self.pixelSize = pixelSize
            self.authorizationRevision = authorizationRevision
        }

        var cacheKey: NSString { "\(url.absoluteString)|\(pixelSize)" as NSString }
    }

    private let images = NSCache<NSString, ArtworkDecodedImage>()
    /// Covers kept decoded outside the cache until the next `hold` call: the big player cover's neighbours.
    /// `images` drops entries in no set order, and more under memory pressure; on the phone the next song's cover
    /// was often gone by the skip, so the cover turned in on an empty tile and its picture faded in after.
    @ObservationIgnored private var held: [NSString: ArtworkDecodedImage] = [:]
    @ObservationIgnored private(set) var holdTask: Task<Void, Never>?
    private let palettes = NSCache<NSURL, ArtworkCachedPalette>()
    private let imageRequests = ArtworkRequestPool<ImageKey, ArtworkDecodedImage>()
    private let paletteRequests = ArtworkRequestPool<ArtworkRequestKey, ArtworkPalette?>()
    private let disk: ArtworkDiskCache

    init(disk: ArtworkDiskCache = .shared) {
        self.disk = disk
        images.countLimit = 1_024
        images.totalCostLimit = 80 * 1_024 * 1_024
        palettes.countLimit = 150
        NotificationCenter.default.addObserver(forName: CoverVersions.didChange, object: nil, queue: nil) {
            [weak self] note in
            let isReplacement = note.userInfo?[CoverVersions.isReplacementKey] as? Bool == true
            Task { @MainActor in
                self?.coverRevision &+= 1
                if isReplacement { self?.coverReplacements &+= 1 }
            }
        }
    }

    /// The newest address of a cover, or of the cover of `item` where the page that loaded it had none.
    public func currentCover(_ url: URL?, item: String? = nil) -> URL? {
        _ = coverRevision
        return CoverVersions.shared.current(url.map(asked), itemId: item).map(asked)
    }

    /// The address a cover is asked at on the current server (`ArtworkAuthorization.asked`). Every way in goes
    /// through it before a cover is looked up, loaded or remembered as gone, so one cover has one address.
    private func asked(_ url: URL) -> URL { authorizer?.asked(url) ?? url }

    /// Loads the newest version of the cover at `url`; `asGiven` loads that very address, for when the newest
    /// can't be fetched.
    func image(for url: URL, pixelSize: Int, asGiven: Bool = false) async throws -> ArtworkDecodedImage {
        let url = asked(asGiven ? url : CoverVersions.shared.current(asked(url)))
        try Task.checkCancellation()
        try ArtworkRedirectDelegate.validate(url, authorizer: authorizer)
        let key = ImageKey(
            url: url, pixelSize: ArtworkImageRequest.bucket(for: CGFloat(pixelSize)),
            authorizationRevision: requestRevision(for: url)
        )
        if let cached = cachedImage(for: key) { return cached }
        let authorizer = authorizer
        let disk = disk
        return try await imageRequests.value(for: key) {
            if let cached = await self.cachedImage(for: key) { return cached }
            let data: Data
            do {
                data = try await disk.data(
                    for: url, authorizer: authorizer, authorizationRevision: key.authorizationRevision)
            } catch let error as URLError where error.code == .fileDoesNotExist {
                CoverVersions.shared.noteGone(url)
                throw error
            }
            try Task.checkCancellation()
            guard let image = ArtworkDecoder.image(from: data, pixelSize: key.pixelSize) else {
                await disk.remove(for: url)
                throw URLError(.cannotDecodeContentData)
            }
            try Task.checkCancellation()
            let decoded = ArtworkDecodedImage(image)
            await self.store(decoded, for: key)
            return decoded
        }
    }

    func palette(for url: URL) async throws -> ArtworkPalette? {
        let url = asked(CoverVersions.shared.current(asked(url)))
        try Task.checkCancellation()
        try ArtworkRedirectDelegate.validate(url, authorizer: authorizer)
        if let cached = palettes.object(forKey: ArtworkCacheIdentity.url(for: url) as NSURL) { return cached.palette }
        let key = ArtworkRequestKey(url: url, authorizationRevision: requestRevision(for: url))
        return try await paletteRequests.value(for: key) {
            let image = try await self.image(for: url, pixelSize: 600)
            try Task.checkCancellation()
            let palette = ArtworkDecoder.palette(from: image.image)
            try Task.checkCancellation()
            if let palette { await self.store(palette, for: url) }
            return palette
        }
    }

    /// Saves covers that are about to show, such as the next songs' in the queue, to disk ahead of time, so the
    /// mini player and lock screen show them at once even when the connection drops before their song starts.
    /// A cover already on disk costs only a file read; nothing is decoded until it's shown.
    public func prefetch(_ urls: [URL]) {
        let authorizer = authorizer
        let disk = disk
        for url in urls.map({ asked(CoverVersions.shared.current(asked($0))) })
        where (try? ArtworkRedirectDelegate.validate(url, authorizer: authorizer)) != nil {
            let revision = requestRevision(for: url)
            Task(priority: .utility) {
                _ = try? await disk.data(for: url, authorizer: authorizer, authorizationRevision: revision)
            }
        }
    }

    /// Decodes a cover into memory ahead of time, such as the next song's for the lock screen and a Bluetooth car
    /// stereo, so `cachedDecodedImage` has it the moment the song starts.
    public func warm(_ url: URL, pixelSize: Int) {
        #if DEBUG
        ArtworkWaitDebug.note("ahead \(url.absoluteString.suffix(70)) px \(pixelSize)", pixels: pixelSize)
        #endif
        Task(priority: .utility) { _ = try? await self.image(for: url, pixelSize: max(1, pixelSize)) }
    }

    /// A cover already decoded at this size, without waiting; nil when it isn't in memory.
    public func cachedDecodedImage(for url: URL, pixelSize: Int) -> CGImage? {
        let url = asked(CoverVersions.shared.current(asked(url)))
        guard (try? ArtworkRedirectDelegate.validate(url, authorizer: authorizer)) != nil else { return nil }
        return cachedImage(
            for: ImageKey(
                url: url, pixelSize: ArtworkImageRequest.bucket(for: CGFloat(max(1, pixelSize))),
                authorizationRevision: requestRevision(for: url)
            ))?.image
    }

    /// Keeps the covers of downloaded songs for good, fetching the ones not yet on the phone, a few at a time.
    /// Returns the addresses that are kept now.
    public func keep(_ urls: [URL]) async -> Set<URL> {
        let authorizer = authorizer
        let disk = disk
        var kept: Set<URL> = []
        for url in Set(urls) {
            let address = asked(CoverVersions.shared.current(asked(url)))
            guard (try? ArtworkRedirectDelegate.validate(address, authorizer: authorizer)) != nil else { continue }
            if await disk.keep(address, authorizer: authorizer) { kept.insert(url) }
            if Task.isCancelled { break }
        }
        return kept
    }

    /// Drops the kept covers of songs that are no longer downloaded; `urls` are the covers still wanted, of every
    /// account: another account's were kept under the address its own server is asked at.
    public func keepOnly(_ urls: [URL]) async {
        let addresses = Set(urls).flatMap { url in
            [url, ArtworkAuthorization.withoutStandIn(url)].flatMap { spelling in
                let current = CoverVersions.shared.current(spelling)
                return [current, asked(current)]
            }
        }
        await disk.keepOnly(addresses)
    }

    func cachedPalette(for url: URL) -> ArtworkPalette? {
        let url = asked(CoverVersions.shared.current(asked(url)))
        guard (try? ArtworkRedirectDelegate.validate(url, authorizer: authorizer)) != nil else { return nil }
        return palettes.object(forKey: ArtworkCacheIdentity.url(for: url) as NSURL)?.palette
    }

    /// The colors of a cover without loading anything: sampled before, or now from a picture of it in memory. The sample
    /// is 40 pixels wide, so the smallest picture will do.
    func knownPalette(for url: URL) -> ArtworkPalette? {
        if let known = cachedPalette(for: url) { return known }
        guard let picture = decodedImage(of: url, near: 600),
            let palette = ArtworkDecoder.palette(from: picture.image)
        else { return nil }
        store(palette, for: asked(CoverVersions.shared.current(asked(url))))
        return palette
    }

    /// The cover as it is in memory at any size, the one nearest to `pixelSize` first.
    func decodedImage(of url: URL, near pixelSize: Int) -> ArtworkDecodedImage? {
        let url = asked(CoverVersions.shared.current(asked(url)))
        guard (try? ArtworkRedirectDelegate.validate(url, authorizer: authorizer)) != nil else { return nil }
        let revision = requestRevision(for: url)
        for size in ArtworkImageRequest.buckets.sorted(by: { abs($0 - pixelSize) < abs($1 - pixelSize) }) {
            if let image = cachedImage(for: ImageKey(url: url, pixelSize: size, authorizationRevision: revision)) {
                return image
            }
        }
        return nil
    }

    func requestRevision(for url: URL?) -> UInt64 {
        guard let url,
            ArtworkAuthorization.isAllstarrURL(url) || url.scheme?.lowercased() == "http"
                || authorizer?.headers(for: url) != nil
        else { return 0 }
        return authorizationRevision
    }

    func cachedImage(for request: ArtworkImageRequest) -> ArtworkDecodedImage? {
        guard let url = request.url, request.pixelSize > 0,
            (try? ArtworkRedirectDelegate.validate(url, authorizer: authorizer)) != nil
        else { return nil }
        return cachedImage(
            for: ImageKey(
                url: url, pixelSize: request.pixelSize, authorizationRevision: request.authorizationRevision
            ))
    }

    private func cachedImage(for key: ImageKey) -> ArtworkDecodedImage? {
        images.object(forKey: key.cacheKey) ?? held[key.cacheKey]
    }

    /// Keeps these covers decoded at the size a view of `size` points shows them, until the next call replaces
    /// them, so a view that shows one of them later has it at once.
    public func hold(_ covers: [(url: URL?, item: String?)], size: CGSize, scale: CGFloat) {
        let pixelSize = ArtworkImageRequest(url: nil, size: size, scale: scale).pixelSize
        let wanted = covers.compactMap { cover -> (url: URL, key: NSString)? in
            guard let source = currentCover(cover.url, item: cover.item), pixelSize > 0 else { return nil }
            let url = asked(CoverVersions.shared.current(asked(source)))
            let key = ImageKey(url: url, pixelSize: pixelSize, authorizationRevision: requestRevision(for: url))
            return (url, key.cacheKey)
        }
        let keys = Set(wanted.map(\.key))
        held = held.filter { keys.contains($0.key) }
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            for cover in wanted where !Task.isCancelled {
                guard let self, self.held[cover.key] == nil else { continue }
                guard let image = try? await self.image(for: cover.url, pixelSize: pixelSize, asGiven: true),
                    !Task.isCancelled
                else { continue }
                self.held[cover.key] = image
            }
        }
    }

    /// Empties the memory cache, as memory pressure can at any moment; held covers stay.
    func dropDecodedImages() {
        images.removeAllObjects()
    }

    private func store(_ image: ArtworkDecodedImage, for key: ImageKey) {
        images.setObject(image, forKey: key.cacheKey, cost: image.byteCount)
    }

    private func store(_ palette: ArtworkPalette, for url: URL) {
        palettes.setObject(ArtworkCachedPalette(palette), forKey: ArtworkCacheIdentity.url(for: url) as NSURL)
    }
}
