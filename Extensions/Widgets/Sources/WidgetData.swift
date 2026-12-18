import CoreGraphics
import Foundation
import ImageIO
import SongbirdModels
import WidgetKit

struct SongbirdWidgetEntry: TimelineEntry, Sendable {
    let date: Date
    let snapshot: WidgetSnapshot
    let images: [String: CGImage]

    init(date: Date, snapshot: WidgetSnapshot, images: [String: CGImage] = [:]) {
        self.date = date
        self.snapshot = snapshot
        self.images = images
    }

    static var preview: Self {
        Self(date: .now, snapshot: .widgetPreview)
    }
}

enum WidgetArtworkSelection: Sendable {
    case nowPlaying, recentlyPlayed, playlists, none

    init(family: WidgetFamily) {
        switch family {
        case .systemSmall: self = .nowPlaying
        case .systemMedium: self = .recentlyPlayed
        case .systemLarge: self = .playlists
        default: self = .none
        }
    }
}

/// Reads only the app's credential-free manifest and local JPEG cache.
enum WidgetSharedData {
    static let nowPlayingURL = URL(string: "songbird://nowplaying")!

    static func collectionURL(for item: WidgetSnapshot.Item, accountID: UUID?) -> URL {
        guard let accountID,
            var components = URLComponents(url: item.deepLink, resolvingAgainstBaseURL: false)
        else { return nowPlayingURL }
        components.queryItems = [URLQueryItem(name: "account", value: accountID.uuidString)]
        return components.url ?? nowPlayingURL
    }

    static func loadSnapshot() -> WidgetSnapshot {
        guard let container = containerURL,
            let data = try? Data(contentsOf: container.appendingPathComponent(WidgetSnapshot.snapshotFileName)),
            let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
        else { return WidgetSnapshot() }
        return snapshot
    }

    /// Resolve symlinks as well as path components before allowing an image read.
    static func artworkURL(for relativePath: String?) -> URL? {
        guard let relativePath, !relativePath.isEmpty, !relativePath.hasPrefix("/"),
            !relativePath.split(separator: "/", omittingEmptySubsequences: false)
                .contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }),
            let container = containerURL?.resolvingSymlinksInPath().standardizedFileURL
        else { return nil }

        let url = container.appendingPathComponent(relativePath).resolvingSymlinksInPath().standardizedFileURL
        guard url.path.hasPrefix(container.path + "/"),
            ["jpg", "jpeg"].contains(url.pathExtension.lowercased())
        else { return nil }
        return url
    }

    private static func artwork(for relativePath: String?) -> CGImage? {
        guard let url = artworkURL(for: relativePath) else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 600,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Called only from detached provider work, never from a SwiftUI body.
    static func loadArtwork(for snapshot: WidgetSnapshot, selection: WidgetArtworkSelection) -> [String: CGImage] {
        var files = Set<String>()
        switch selection {
        case .nowPlaying:
            if let file = snapshot.nowPlaying?.artworkFile { files.insert(file) }
        case .recentlyPlayed:
            for item in snapshot.recentlyPlayed.prefix(4) {
                if let file = item.artworkFile { files.insert(file) }
            }
        case .playlists:
            if let hero = snapshot.pinnedPlaylists.first {
                if hero.artworkFiles.isEmpty {
                    if let file = hero.artworkFile { files.insert(file) }
                } else {
                    files.formUnion(hero.artworkFiles.prefix(4))
                }
            }
            for item in snapshot.pinnedPlaylists.dropFirst().prefix(2) {
                if let file = item.artworkFile { files.insert(file) }
            }
        case .none:
            break
        }
        return files.reduce(into: [:]) { result, file in
            if let image = artwork(for: file) { result[file] = image }
        }
    }

    private static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroupID)
    }
}

struct SongbirdTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> SongbirdWidgetEntry { .preview }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SongbirdWidgetEntry) -> Void) {
        if context.isPreview {
            completion(.preview)
            return
        }
        let selection = WidgetArtworkSelection(family: context.family)
        Task.detached(priority: .userInitiated) {
            let snapshot = WidgetSharedData.loadSnapshot()
            completion(
                SongbirdWidgetEntry(
                    date: .now, snapshot: snapshot,
                    images: WidgetSharedData.loadArtwork(for: snapshot, selection: selection)))
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SongbirdWidgetEntry>) -> Void) {
        let selection = WidgetArtworkSelection(family: context.family)
        Task.detached(priority: .utility) {
            let now = Date.now
            let snapshot = WidgetSharedData.loadSnapshot()
            let images = WidgetSharedData.loadArtwork(for: snapshot, selection: selection)
            var entries = [SongbirdWidgetEntry(date: now, snapshot: snapshot, images: images)]
            // The ring advances using local timeline entries; the rectangular bar uses a system timer.
            // App playback events also reload this timeline immediately.
            if let playing = snapshot.nowPlaying, playing.isPlaying, let duration = playing.duration {
                for minute in 1..<15 {
                    let date = now.addingTimeInterval(TimeInterval(minute * 60))
                    entries.append(SongbirdWidgetEntry(date: date, snapshot: snapshot, images: images))
                    if playing.elapsed(at: date) >= duration { break }
                }
            }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60))))
        }
    }
}

extension WidgetSnapshot {
    /// Gallery and canvas content only; real empty snapshots never show sample music.
    static var widgetPreview: Self {
        Self(
            nowPlaying: NowPlaying(
                id: "widget-preview-paper", title: "Two Moons Over Ohio", artist: "Juno Reyes",
                isPlaying: true, progress: 82, duration: 216
            ),
            recentlyPlayed: [
                Item(id: "widget-preview-paper", title: "Paper Moons", subtitle: "Juno Reyes", kind: .album),
                Item(id: "widget-preview-northern", title: "Northern Lights", subtitle: "Aster Vale", kind: .album),
                Item(id: "widget-preview-ember", title: "Ember Season", subtitle: "Mira Sol", kind: .album),
                Item(id: "widget-preview-halcyon", title: "Halcyon Days", subtitle: "The Halcyons", kind: .album),
            ],
            pinnedPlaylists: [
                Item(
                    id: "widget-preview-rotation",
                    title: String(localized: "Heavy Rotation", comment: "Sample content shown in the widget gallery."),
                    subtitle: String(
                        localized: "50 songs · refreshed 4:00 AM",
                        comment: "Sample content shown in the widget gallery."), kind: .playlist),
                Item(
                    id: "widget-preview-longlost",
                    title: String(localized: "Long Lost", comment: "Sample content shown in the widget gallery."),
                    subtitle: String(localized: "38 songs", comment: "Sample content shown in the widget gallery."),
                    kind: .playlist),
                Item(
                    id: "widget-preview-halcyon",
                    title: String(localized: "Just Dropped", comment: "Sample content shown in the widget gallery."),
                    subtitle: String(
                        localized: "9 new releases", comment: "Sample content shown in the widget gallery."),
                    kind: .playlist),
            ]
        )
    }
}
