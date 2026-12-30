import CoreGraphics
import Foundation
import ImageIO
import MediaPlayer
import SongbirdModels

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Publishes playback metadata and artwork to the system's Now Playing surfaces.
@MainActor
public final class NowPlayingCenter {
    private let center = MPNowPlayingInfoCenter.default()
    private let artworkLoader = NowPlayingArtworkLoader()
    private var artworkTask: Task<Void, Never>?
    private var artworkKey: ArtworkKey?
    private var artwork: MPMediaItemArtwork?
    private var info: [String: Any] = [:]
    private var updatedAt: TimeInterval = 0

    /// The listener's own headers for a cover's address (`CustomHeaders`), none where it isn't their server's. The
    /// cover is asked for outside the app's signed sessions, and a server behind a protected address answers 403
    /// without them. Asked only when a cover is about to be fetched.
    public var artworkHeaders: @MainActor (URL) -> [String: String] = { _ in [:] }
    /// The app's own cover cache. Without it every song change downloaded its cover again, and the lock screen,
    /// CarPlay and Bluetooth car stereos showed no cover for a second or more on a weak connection. Nil, or no
    /// picture from it, falls back to fetching the cover here.
    public var artworkSource: (any NowPlayingArtworkSource)?
    private var preparedURL: URL?
    /// The playing song as Siri knows it from the app (`MPAppEntityIdentifier`, from iOS 27), so "add this to my
    /// playlist" comes back with the song it means. The app sets it, because what it tells Siri about is its own.
    public static var siriIdentifiers: @MainActor (PlayableTrack) -> [Any] = { _ in [] }

    private struct ArtworkKey: Equatable, Sendable {
        let trackID: String
        let url: URL
    }

    /// Creates a publisher without changing the system's current metadata.
    public init() {}

    deinit {
        artworkTask?.cancel()
    }

    /// Publishes a load, transport, seek, or track change; the system interpolates position between calls.
    public func update(
        track: PlayableTrack?,
        status: PlaybackStatus,
        position: TimeInterval,
        duration: TimeInterval?,
        queueIndex: Int?,
        queueCount: Int?
    ) {
        guard let track else {
            clear()
            return
        }

        let key = track.artworkURL.map { ArtworkKey(trackID: track.id, url: $0) }
        if artworkKey != key {
            artworkTask?.cancel()
            artworkTask = nil
            // A cover already in memory goes out with the title. Many Bluetooth car stereos ask for the cover once,
            // when the song changes, and miss one published a moment later until the next song.
            artwork = key.flatMap { artworkSource?.cachedImage(for: $0.url) }.map(Self.makeArtwork(from:))
            artworkKey = key
        }

        info = Self.makeInfo(
            track: track, status: status, position: position, duration: duration,
            queueIndex: queueIndex, queueCount: queueCount
        )
        info[MPMediaItemPropertyArtwork] = artwork
        if #available(iOS 27.0, macOS 27.0, *) {
            let identifiers = Self.siriIdentifiers(track)
            if !identifiers.isEmpty { info[MPNowPlayingInfoPropertyAppEntityIdentifiers] = identifiers }
        }
        updatedAt = ProcessInfo.processInfo.systemUptime
        center.nowPlayingInfo = info
        center.playbackState = Self.playbackState(for: status)

        guard let key, artwork == nil, artworkTask == nil else { return }
        let loader = artworkLoader
        let source = artworkSource
        let headers = artworkHeaders(key.url)
        artworkTask = Task { @MainActor [weak self] in
            var image = await source?.image(for: key.url)
            if image == nil, !Task.isCancelled { image = await loader.image(at: key.url, headers: headers) }
            guard !Task.isCancelled, let self, self.artworkKey == key else { return }
            self.artworkTask = nil
            guard let image else { return }
            self.artwork = Self.makeArtwork(from: image)
            self.attachArtwork()
        }
    }

    /// Has the next song's cover ready in memory, so it is published together with that song's title.
    public func prepareArtwork(next url: URL?) {
        guard url != preparedURL else { return }
        preparedURL = url
        if let url { artworkSource?.prepare(url) }
    }

    /// Whether what the system was last told has moved more than a second from where the song is. A car stereo
    /// over Bluetooth draws its progress from the elapsed time and rate it was given; a seek that changed neither
    /// the song nor its state (restarting it from the car) left the car's bar where it was.
    public func hasDrifted(from position: TimeInterval) -> Bool {
        guard let elapsed = info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval else { return false }
        let rate = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? 0
        return Self.drifts(
            elapsed: elapsed, rate: rate, since: ProcessInfo.processInfo.systemUptime - updatedAt, position: position)
    }

    /// Where the system's clock puts the song against where it is, past a second either way.
    public nonisolated static func drifts(
        elapsed: TimeInterval, rate: Double, since: TimeInterval, position: TimeInterval
    ) -> Bool {
        abs(elapsed + rate * max(0, since) - position) > 1
    }

    /// Removes metadata and cancels any artwork request for the current track.
    public func clear() {
        artworkTask?.cancel()
        artworkTask = nil
        artworkKey = nil
        artwork = nil
        info = [:]
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    /// Builds metadata from values without reading or writing the system Now Playing center.
    public nonisolated static func makeInfo(
        track: PlayableTrack?,
        status: PlaybackStatus,
        position: TimeInterval,
        duration: TimeInterval?,
        queueIndex: Int?,
        queueCount: Int?
    ) -> [String: Any] {
        guard let track else { return [:] }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: MediaTitleFormatting.song(track.title),
            MPMediaItemPropertyArtist: MediaTitleFormatting.artist(track.artist),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: status == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        info[MPMediaItemPropertyAlbumTitle] = MediaTitleFormatting.album(track.album)
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = queueIndex
        info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queueCount
        return info
    }

    private static func playbackState(for status: PlaybackStatus) -> MPNowPlayingPlaybackState {
        switch status {
        case .playing: .playing
        case .paused: .paused
        case .loading, .buffering: .interrupted
        case .idle, .failed: .stopped
        }
    }

    private static func makeArtwork(from image: CGImage) -> MPMediaItemArtwork {
        let size = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in
            #if os(iOS)
            return UIImage(cgImage: image)
            #elseif os(macOS)
            return NSImage(cgImage: image, size: size)
            #endif
        }
    }

    private func attachArtwork() {
        let now = ProcessInfo.processInfo.systemUptime
        // Re-publishing an old elapsed time would rewind the system's interpolated position.
        if let rate = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double,
            let position = info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double
        {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position + (now - updatedAt) * rate
        }
        updatedAt = now
        info[MPMediaItemPropertyArtwork] = artwork
        center.nowPlayingInfo = info
    }
}

/// Where the system's Now Playing covers come from: the app's own cover cache, at the size they are shown at.
@MainActor
public protocol NowPlayingArtworkSource: AnyObject {
    /// The cover, read from the cache or fetched into it; nil when it can't be had.
    func image(for url: URL) async -> CGImage?
    /// The cover when it is already decoded in memory, without waiting.
    func cachedImage(for url: URL) -> CGImage?
    /// Decodes the cover into memory ahead of time.
    func prepare(_ url: URL)
}

/// Takes the listener's own headers off a redirect that leaves the cover's host (`RedirectHeaders`).
private final class NowPlayingArtworkRedirects: NSObject, URLSessionTaskDelegate {
    private let origin: URL
    private let names: [String]

    init(origin: URL, names: [String]) {
        self.origin = origin
        self.names = names
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        RedirectHeaders.request(request, from: origin, withholding: names)
    }

    /// Lets through a server whose certificate the listener chose to trust (`ServerTrust`). The shared session
    /// has no delegate of its own, so iOS asks the request's.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        ServerTrust.shared.answer(challenge, completionHandler: completionHandler)
    }
}

private actor NowPlayingArtworkLoader {
    private var images: [URL: CGImage] = [:]
    private var recentURLs: [URL] = []

    func image(at url: URL, headers: [String: String]) async -> CGImage? {
        if let image = images[url] {
            touch(url)
            return image
        }
        do {
            var request = URLRequest(url: url)
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let (data, response) = try await URLSession.shared.data(
                for: request, delegate: NowPlayingArtworkRedirects(origin: url, names: Array(headers.keys))
            )
            try Task.checkCancellation()
            if let response = response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
                return nil
            }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1_024,
                        kCGImageSourceShouldCacheImmediately: true,
                    ] as CFDictionary)
            else { return nil }
            try Task.checkCancellation()
            images[url] = image
            touch(url)
            if recentURLs.count > 20 {
                images.removeValue(forKey: recentURLs.removeFirst())
            }
            return image
        } catch {
            return nil
        }
    }

    private func touch(_ url: URL) {
        recentURLs.removeAll { $0 == url }
        recentURLs.append(url)
    }
}
