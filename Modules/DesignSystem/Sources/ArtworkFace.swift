import CoreGraphics
import Foundation
import Vision

/// Where the topmost head sits in a picture, as fractions of its height, and the picture's shape: what a photo that
/// runs under the status bar needs to keep a head, hair included, clear of the Dynamic Island. Found on the device
/// with Apple's Vision framework; the picture goes nowhere.
public struct ArtworkFace: Equatable, Sendable {
    /// The top of the head from the picture's top edge: the face's own top raised by six tenths of its height for
    /// the hair above it (so the hair and everything below is in frame).
    public var top: CGFloat
    /// The chin, from the picture's top edge.
    public var bottom: CGFloat
    /// The picture's width over its height.
    public var aspect: CGFloat

    /// What an earlier look at this picture found, without loading or looking again; nil when it hasn't been
    /// looked at. `.some(nil)` is a picture known to show no face.
    public static func known(for url: URL?) -> ArtworkFace?? {
        guard let url else { return nil }
        let key = key(for: url)
        if let found = cache.object(forKey: key as NSString) { return .some(found.face) }
        guard let stored = (UserDefaults.standard.dictionary(forKey: storeKey) as? [String: [Double]])?[key] else {
            return nil
        }
        let face =
            stored.count == 3
            ? ArtworkFace(top: CGFloat(stored[0]), bottom: CGFloat(stored[1]), aspect: CGFloat(stored[2])) : nil
        cache.setObject(Found(face), forKey: key as NSString)
        return .some(face)
    }

    /// The topmost face of the picture at `url`, or nil when it shows none (or can't be loaded). A picture is looked
    /// at once: the answer is kept across launches.
    public static func load(from url: URL?) async -> ArtworkFace? {
        guard let url else { return nil }
        if let known = known(for: url) { return known }
        guard let decoded = try? await ArtworkPipeline.shared.image(for: url, pixelSize: 600) else { return nil }
        let face = await Task.detached(priority: .utility) { find(in: decoded.image) }.value
        remember(face, for: url)
        return face
    }

    static func find(in image: CGImage) -> ArtworkFace? {
        guard image.height > 0 else { return nil }
        let request = VNDetectFaceRectanglesRequest()
        #if targetEnvironment(simulator)
        // The simulator has no neural engine for Vision to run on.
        request.usesCPUOnly = true
        #endif
        #if DEBUG
        let began = ContinuousClock.now
        #endif
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            #if DEBUG
            FileHandle.standardError.write(Data("ARTISTFACE failed: \(error)\n".utf8))
            #endif
            return nil
        }
        #if DEBUG
        // `ARTISTFACE` lines say how long a look took, on whatever device ran it.
        let took = began.duration(to: .now)
        FileHandle.standardError.write(
            Data(
                "ARTISTFACE looked for \(took.formatted(.units(allowed: [.milliseconds], width: .narrow))), \(request.results?.count ?? 0) faces\n"
                    .utf8))
        #endif
        // Vision measures from the bottom-left corner, so the topmost face has the largest upper edge.
        guard let box = request.results?.map(\.boundingBox).max(by: { $0.maxY < $1.maxY }) else { return nil }
        return ArtworkFace(
            top: max(0, 1 - box.maxY - box.height * 0.6), bottom: min(1, 1 - box.minY),
            aspect: CGFloat(image.width) / CGFloat(image.height)
        )
    }

    private static func remember(_ face: ArtworkFace?, for url: URL) {
        let key = key(for: url)
        cache.setObject(Found(face), forKey: key as NSString)
        var stored = (UserDefaults.standard.dictionary(forKey: storeKey) as? [String: [Double]]) ?? [:]
        // A few hundred pictures is a few kilobytes; past that the oldest answers aren't worth keeping apart.
        if stored.count >= 400 { stored.removeAll() }
        stored[key] = face.map { [Double($0.top), Double($0.bottom), Double($0.aspect)] } ?? []
        UserDefaults.standard.set(stored, forKey: storeKey)
    }

    private static func key(for url: URL) -> String { ArtworkCacheIdentity.url(for: url).absoluteString }

    private static let storeKey = "artwork.faces.v1"

    private final class Found {
        let face: ArtworkFace?
        init(_ face: ArtworkFace?) { self.face = face }
    }

    /// NSCache may be used from any thread.
    private nonisolated(unsafe) static let cache: NSCache<NSString, Found> = {
        let cache = NSCache<NSString, Found>()
        cache.countLimit = 400
        return cache
    }()
}
