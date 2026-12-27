import DesignSystem
import ImageIO
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit
import WebKit

extension EnvironmentValues {
    /// Where a search result was found and the services it is also on. Nil outside search.
    @Entry var searchedOrigin: SearchResultOrigin? = nil
}

/// The other services a combined song is on: small marks before the row's own one, so that the row marks still run
/// down the list in one straight line.
struct SongAlsoOnMarks: View {
    let itemId: String
    let origin: SearchResultOrigin
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    /// More marks than this would take the title's room; a number stands for the rest.
    static let limit = 3
    /// What the marks and the number take at most. A wide row keeps this much for them, so its columns stay in line.
    static let columnWidth: CGFloat = 80

    var body: some View {
        let services = origin.combinedServices(besides: factsStore?.facts(for: itemId), itemId: itemId)
        if !services.isEmpty {
            HStack(spacing: 3) {
                ForEach(services.prefix(Self.limit), id: \.id) { SongProviderIcon(provider: $0, size: 16) }
                if services.count > Self.limit {
                    Text(verbatim: "+\(services.count - Self.limit)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize()
            .accessibilityHidden(true)
        }
    }
}

/// What a song row says about where the song is from: one quiet mark
/// for a song that is streamed, with the kept-copy mark before it, and for one of the listener's own the mark of
/// the server the library lives on, the same one Now Playing and Song details show for it.
/// The own mark shows in lists that can also hold streamed songs
/// (`marksOwnSongs`); a list that is the listener's alone, like Songs or an album's tracks, stays clean. Which service a
/// streamed song plays from shows in Now Playing and Song details once it plays: a row that named a service was
/// naming the server's forecast, which could say Deezer and then play from Apple Music. Albums and artists keep
/// their service's mark. The download mark is on the cover (`songCoverDownloadBadge`), and explicit is beside
/// the title.
struct SongRowAccessories: View {
    let itemId: String
    var song: LibraryTrack? = nil
    var showsProvider = true
    /// The list can hold streamed songs too, so the listener's own carry the library server's mark.
    var marksOwnSongs = false
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.wideSongRow) private var wideSongRow
    @Environment(\.searchedOrigin) private var searchedOrigin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsDetails = false

    private var facts: ItemFacts? { factsStore?.facts(for: itemId) }

    /// A service's own id says so before the facts arrive; a recording's id (`ext-allstarr-…`, as in a playlist) can
    /// be either, so it waits for them.
    static func isServiceID(_ id: String) -> Bool {
        id.hasPrefix("ext-") && !id.hasPrefix("ext-allstarr-")
    }

    var body: some View {
        let facts = self.facts
        let isStreamed = facts?.isExternal ?? Self.isServiceID(itemId)
        // The library server's mark for one of the listener's own: by the facts, or by the id before they arrive
        // (`ItemFactsSource`; a recording's id can be either and waits). Nil on a server without allstarr, where
        // every song is the listener's own and no row needs to say so.
        let ownMark =
            marksOwnSongs && !isStreamed
            ? factsStore?.source(for: facts, itemId: itemId).provider : nil
        let isKeeping = facts?.isExternal == true && facts?.keep.state == .inProgress
        // A wide row has a column for one mark. Beside it the progress would push the length out of line.
        let showsProgressAlone = isKeeping && wideSongRow != nil
        HStack(spacing: 6) {
            // The copy's progress comes first, so the source marks run down the list in one straight line.
            if let facts, isKeeping {
                SongKeepGlyph(keep: facts.keep)
                    .frame(width: showsProgressAlone ? 26 : nil)
                    .modifier(SongAccessoryAppearance())
            }
            // A wide row has a column of its own for them, and the largest text needs the room for the words.
            if let searchedOrigin, wideSongRow == nil, !dynamicTypeSize.isAccessibilitySize {
                SongAlsoOnMarks(itemId: itemId, origin: searchedOrigin)
            }
            if showsProgressAlone {
                EmptyView()
            } else if showsProvider, isStreamed, factsStore?.isEnabled == true, facts?.keep.state == .kept {
                // allstarr holds its own copy and plays that, so allstarr is the song's source.
                opensDetails(
                    SongProviderIcon(
                        provider: DetailServicesRow.serviceProvider(id: "allstarr", name: "allstarr"), size: 26),
                    label: "Song details, saved on your server")
            } else if showsProvider, isStreamed, factsStore?.isEnabled == true {
                if let service = facts?.unmatchedService {
                    opensDetails(
                        SongProviderIcon(provider: service, size: 26),
                        label: "Song details, streamed, found on \(service.name)")
                } else {
                    opensDetails(SongStreamedMark(size: 26), label: "Song details, streamed")
                        // Which of the two marks it is only the facts know: until then the place stays empty.
                        .opacity(facts == nil ? 0 : 1)
                }
            } else if showsProvider, let ownMark {
                opensDetails(SongProviderIcon(provider: ownMark, size: 26), label: "Song details, in your library")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .task(
            id: SongFactsRequest(
                itemId: itemId, generation: factsStore?.generation,
                isPlaceholder: redactionReasons.contains(.placeholder)
            )
        ) {
            // A loading screen's stand-in rows ("loading-0" and so on) name no song: asked anyway, each came back
            // unknown and was asked again every ten seconds while the stand-ins showed.
            guard !redactionReasons.contains(.placeholder) else { return }
            factsStore?.request([itemId])
        }
        .sheet(isPresented: $showsDetails) {
            if let song { SongDetailsSheet(song: song) }
        }
        .onChange(of: factsStore?.generation) { showsDetails = false }
        .onChange(of: itemId) { showsDetails = false }
    }

    /// A source mark that opens Song details, with room around it for a finger.
    private func opensDetails(_ mark: some View, label: LocalizedStringKey) -> some View {
        mark
            .modifier(SongAccessoryAppearance())
            .padding(15)
            .contentShape(.rect)
            .padding(-15)
            .highPriorityGesture(TapGesture().onEnded { if song != nil { showsDetails = true } })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if song != nil { showsDetails = true } }
    }
}

extension ItemFacts {
    /// The service a streamed song was found on, while the server hasn't matched it to a recording. A matched song can
    /// play from any service it is linked to, so a row that named one was wrong as often as not.
    var unmatchedService: AllstarrProvider? { isExternal && canonicalRecordingId == nil ? provider : nil }
}

/// The mark of a streamed song the server has matched to a recording: radio waves in the quiet glass square the
/// service icons sit in elsewhere, naming no service.
struct SongStreamedMark: View {
    var size: CGFloat = 24
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: size * 0.225, style: .continuous) }

    var body: some View {
        let ink = colorScheme == .dark ? Color.white : Color(.label)
        Image(systemName: "dot.radiowaves.left.and.right")
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(ink.opacity(0.9))
            .frame(width: size, height: size)
            .background(reduceTransparency ? Color(.secondarySystemBackground) : ink.opacity(0.1), in: shape)
            .overlay {
                shape.strokeBorder(
                    reduceTransparency ? ink : (colorScheme == .dark ? .white.opacity(0.22) : .black.opacity(0.1)),
                    lineWidth: 0.5
                )
            }
            .accessibilityHidden(true)
    }
}

struct SongRowFactsAccessibility: ViewModifier {
    let song: LibraryTrack
    var showsDetailsAction = false
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var downloads = DownloadManager.shared
    @State private var showsDetails = false

    private var description: String {
        let facts = factsStore?.facts(for: song.id)
        var parts: [String] = []
        if facts?.isExternal == true {
            parts.append(
                facts?.unmatchedService.map { String(localized: "Streamed, found on \($0.name)") }
                    ?? String(localized: "Streamed"))
            if facts?.keep.state == .kept { parts.append(String(localized: "Copy kept on your server")) }
            if facts?.keep.state == .inProgress { parts.append(String(localized: "Keeping a copy on your server")) }
        }
        if let accountId = accounts?.currentAccountId, downloads.accountId == accountId, downloads.isDownloaded(song.id)
        {
            parts.append(String(localized: "Downloaded"))
        }
        if facts?.explicit == true, song.isExplicit != true { parts.append(String(localized: "Explicit")) }
        return parts.joined(separator: ", ")
    }

    func body(content: Content) -> some View {
        content
            .accessibilityValue(description)
            .accessibilityActions {
                if showsDetailsAction {
                    Button("Song Details") { showsDetails = true }
                }
            }
            .sheet(isPresented: $showsDetails) { SongDetailsSheet(song: song) }
            .onChange(of: factsStore?.generation) { showsDetails = false }
            .onChange(of: song.id) { showsDetails = false }
    }
}

private struct SongAccessoryAppearance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) { visible = true }
            }
    }
}

private struct SongFactsRequest: Hashable {
    let itemId: String
    let generation: UUID?
    let isPlaceholder: Bool
}

struct SongKeepGlyph: View {
    let keep: ItemFacts.Keep

    var body: some View {
        Group {
            switch keep.state {
            case .inProgress:
                if let progress = keep.progress, progress.isFinite {
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 1.5)
                        Circle()
                            .trim(from: 0, to: min(max(progress, 0), 1))
                            .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 14, height: 14)
                    .accessibilityValue(min(max(progress, 0), 1).formatted(.percent.precision(.fractionLength(0))))
                } else {
                    LoadingDots(size: .mini)
                        .controlSize(.mini)
                        .frame(width: 14, height: 14)
                }
            case .kept:
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 18, height: 18)
                    .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: SongbirdRadius.mark))
            case .none, .failed:
                EmptyView()
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            keep.state == .kept
                ? String(localized: "Copy kept on your server") : String(localized: "Keeping a copy on your server"))
    }
}

/// The copy ring before its percentage is known: an arc going round once a second, still with Reduce Motion.
private struct SongSaveWaitingArc: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        FrameTimeline(paused: reduceMotion) { date in
            let turn = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(turn * 360 - 90))
        }
    }
}

/// The favorite star's copy-progress ring and small retained-copy badge.
struct SongSaveGlyph: View {
    let isSaved: Bool
    var keep: ItemFacts.Keep? = nil
    var size: CGFloat = 20
    var weight: Font.Weight = .regular
    var controlSize: CGFloat = 46
    var badgeBackground: Color = Color(.systemBackground)
    var badgeForeground: Color = SongbirdColor.accent

    var body: some View {
        Image(systemName: isSaved ? "star.fill" : "star")
            .font(.system(size: size, weight: weight))
            .frame(width: controlSize, height: controlSize)
            .overlay {
                if isSaved, keep?.state == .inProgress {
                    if let progress = keep?.progress, progress.isFinite {
                        Circle()
                            .trim(from: 0, to: min(max(progress, 0), 1))
                            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .padding(2)
                    } else {
                        // No percentage yet: an arc goes round where the ring will fill. Loading dots stood here
                        // and landed on top of the star.
                        SongSaveWaitingArc()
                            .padding(2)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSaved, keep?.state == .kept {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(badgeForeground)
                        .frame(width: 18, height: 18)
                        .background(badgeBackground, in: .circle)
                        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }

    static func label(isSaved: Bool, keep: ItemFacts.Keep?) -> String {
        guard isSaved else { return String(localized: "Favorite") }
        return switch keep?.state {
        case .kept: String(localized: "Favorite, copy kept on your server")
        case .inProgress: String(localized: "Favorite, keeping a copy on your server")
        default: String(localized: "Favorite", comment: "The song is in the listener's favorites.")
        }
    }
}

/// The explicit mark beside a song's title, from the library's own metadata or from allstarr's details once they
/// arrive. Beside the title rather than among the row's icons, so service icons and durations line up on every row.
struct SongTitleExplicitMark: View {
    let itemId: String
    let isExplicit: Bool?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?

    var body: some View {
        if isExplicit == true || factsStore?.facts(for: itemId)?.explicit == true {
            ExplicitBadge()
        }
    }
}

/// An authenticated source mark in a neutral or song-tinted glass bubble.
struct SongProviderIcon: View {
    let provider: AllstarrProvider?
    var size: CGFloat = 24
    var style: Style = .neutral
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loadedIcon: LoadedIcon?
    /// The request that ended without any mark.
    @State private var unavailable: IconRequest?

    enum Style {
        case neutral
        /// On a cover's own color, in the color its text has there.
        case nowPlaying(tint: Color, ink: Color)
    }

    private var markSize: CGFloat { size * 0.58 }
    /// An app icon's squircle, so the badge reads as "the app this plays from".
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: size * 0.225, style: .continuous) }
    /// A colored icon fills the whole badge, so it loads at the badge's size.
    private var pixelSize: Int { Int(min(256, max(16, ceil(markSize * displayScale)))) }
    private var isNowPlaying: Bool {
        if case .nowPlaying = style { return true }
        return false
    }
    private var markColor: Color {
        if case .nowPlaying(_, let ink) = style { return ink }
        return colorScheme == .dark ? .white : Color(.label)
    }
    private var fillColor: Color {
        switch style {
        case .neutral:
            if reduceTransparency { return Color(.secondarySystemBackground) }
            return (colorScheme == .dark ? Color.white : Color(.label)).opacity(0.1)
        case .nowPlaying(let tint, _):
            return reduceTransparency ? tint : tint.mix(with: .white, by: 0.4).opacity(0.4)
        }
    }
    private var borderColor: Color {
        if reduceTransparency { return isNowPlaying ? markColor : Color(.label) }
        return isNowPlaying ? .white.opacity(0.45) : (colorScheme == .dark ? .white.opacity(0.22) : .black.opacity(0.1))
    }
    private var highlightColor: Color {
        .white.opacity(isNowPlaying ? 0.5 : (colorScheme == .dark ? 0.22 : 0.9))
    }

    var body: some View {
        let request = IconRequest(
            provider: provider, generation: factsStore?.generation, pixelSize: pixelSize,
            glyphKey: provider.flatMap { factsStore?.providerIconCacheKey($0, glyph: true, pixelSize: pixelSize) },
            iconKey: provider.flatMap { factsStore?.providerIconCacheKey($0, glyph: false, pixelSize: pixelSize) }
        )
        let icon = resolvedIcon(for: request)
        // A service the server names no mark for has nothing to wait for.
        let hasMark = provider.map { $0.glyphURL != nil || $0.iconURL != nil } ?? false
        let initial = unavailable == request || !hasMark ? provider?.name.first.map { String($0).uppercased() } : nil
        // A service's colored mark is already an app icon, so it is the badge itself; a frame around it read as a
        // box inside a box. Monochrome glyphs keep the glass bubble.
        let isColoredIcon = icon.map { !$0.isGlyph } ?? false
        ZStack {
            if !isColoredIcon {
                shape
                    .fill(fillColor)
                    .overlay {
                        shape.strokeBorder(borderColor, lineWidth: 0.5)
                    }
                    .overlay {
                        if !reduceTransparency {
                            shape
                                .strokeBorder(highlightColor, lineWidth: 1)
                                .padding(0.5)
                                .mask {
                                    LinearGradient(
                                        stops: [
                                            .init(color: .white, location: 0), .init(color: .clear, location: 0.5),
                                        ],
                                        startPoint: .top, endPoint: .bottom
                                    )
                                }
                        }
                    }
                    .shadow(color: isNowPlaying && !reduceTransparency ? .black.opacity(0.25) : .clear, radius: 2, y: 1)
            }
            if let icon {
                let isGlyph = icon.isGlyph
                // Every service's colored mark reads as the same app-icon square: a logo drawn on transparency (a
                // heart, a wordmark) sits on a white plate instead of floating in an empty outlined box.
                let fillsBadge = isGlyph || SongProviderIconCache.shared.fillsItsSquare(icon.image, key: icon.id)
                let side = isGlyph ? markSize : (fillsBadge ? size : size * 0.7)
                ZStack {
                    if !fillsBadge { shape.fill(.white) }
                    Image(uiImage: icon.image)
                        .renderingMode(isGlyph ? .template : .original)
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(markColor)
                        .frame(width: side, height: side)
                        .mask {
                            if isGlyph || !fillsBadge {
                                Rectangle()
                            } else {
                                shape
                            }
                        }
                }
                .frame(width: size, height: size)
                .overlay {
                    // A hairline keeps a colored icon's edge readable on art of the same color.
                    if !isGlyph { shape.strokeBorder(borderColor.opacity(0.6), lineWidth: 0.5) }
                }
                .shadow(
                    color: !isGlyph && isNowPlaying && !reduceTransparency ? .black.opacity(0.25) : .clear, radius: 2,
                    y: 1
                )
                .id(icon.id)
                .transition(.opacity)
            } else if let initial {
                Text(initial)
                    .font(.system(size: markSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(markColor)
            }
        }
        .frame(width: size, height: size)
        // The badge keeps its place but stays invisible until its mark is ready, then fades in: an empty frame
        // read as a missing icon. A mark that can't be had leaves the service's initial, not a gap in the row.
        .opacity(icon == nil && initial == nil ? 0 : 1)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: icon?.id)
        .accessibilityHidden(true)
        .task(id: request) {
            guard let provider else { return }
            guard let factsStore else {
                unavailable = request
                return
            }
            if provider.glyphURL != nil, let key = request.glyphKey,
                let image = await SongProviderIconCache.shared.image(
                    for: key, glyph: true, pixelSize: request.pixelSize,
                    load: {
                        await factsStore.providerIcon(provider, glyph: true, pixelSize: request.pixelSize)
                    })
            {
                guard !Task.isCancelled, request.generation == factsStore.generation else { return }
                loadedIcon = LoadedIcon(request: request, image: image, isGlyph: true)
                return
            }
            guard !Task.isCancelled, request.generation == factsStore.generation else { return }
            guard let key = request.iconKey else {
                // Its only mark is the one-color one, which couldn't be had.
                if provider.iconURL == nil { unavailable = request }
                return
            }
            // A letter beats a gap only once the mark is known to be missing, not while it is on its way.
            defer { if loadedIcon?.request != request, !Task.isCancelled { unavailable = request } }
            let image = await SongProviderIconCache.shared.image(
                for: key, pixelSize: request.pixelSize,
                load: {
                    await factsStore.providerIcon(provider)
                })
            guard !Task.isCancelled, request.generation == factsStore.generation, let image else { return }
            loadedIcon = LoadedIcon(request: request, image: image, isGlyph: false)
        }
    }

    private struct ResolvedIcon {
        let image: UIImage
        let isGlyph: Bool
        let id: String
    }

    /// While a refreshed icon loads, the previous one for the same provider stays; the id change then
    /// crossfades the two.
    private func resolvedIcon(for request: IconRequest) -> ResolvedIcon? {
        if let key = request.glyphKey, let image = SongProviderIconCache.shared.cached(for: key) {
            return ResolvedIcon(image: image, isGlyph: true, id: key)
        }
        if let key = request.iconKey, let image = SongProviderIconCache.shared.cached(for: key) {
            return ResolvedIcon(image: image, isGlyph: false, id: key)
        }
        guard let loadedIcon, loadedIcon.request.provider == request.provider,
            loadedIcon.request.generation == request.generation
        else { return nil }
        let id = (loadedIcon.isGlyph ? loadedIcon.request.glyphKey : loadedIcon.request.iconKey) ?? ""
        return ResolvedIcon(image: loadedIcon.image, isGlyph: loadedIcon.isGlyph, id: id)
    }

    private struct IconRequest: Hashable {
        let provider: AllstarrProvider?
        let generation: UUID?
        let pixelSize: Int
        let glyphKey: String?
        let iconKey: String?
    }

    private struct LoadedIcon {
        let request: IconRequest
        let image: UIImage
        let isGlyph: Bool
    }
}

@MainActor
final class SongProviderIconCache {
    static let shared = SongProviderIconCache()
    private let images = NSCache<NSString, UIImage>()
    private var pending: [String: Task<UIImage?, Never>] = [:]

    init() {
        images.countLimit = 128
        images.totalCostLimit = 8 * 1_024 * 1_024
    }

    func cached(for key: String?) -> UIImage? {
        key.flatMap { images.object(forKey: $0 as NSString) }
    }

    private var fillsSquare: [String: Bool] = [:]

    /// Whether a colored mark is a full app-icon square (nearly every pixel opaque) or a logo on transparency.
    func fillsItsSquare(_ image: UIImage, key: String) -> Bool {
        if let known = fillsSquare[key] { return known }
        let fills = Self.opaqueShare(of: image) > 0.85
        fillsSquare[key] = fills
        return fills
    }

    /// The share of an image's area that is mostly opaque, read from a 16 × 16 copy.
    private nonisolated static func opaqueShare(of image: UIImage) -> Double {
        guard let cgImage = image.cgImage else { return 1 }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return 1 }
        let opaque = stride(from: 3, to: pixels.count, by: 4).filter { pixels[$0] > 200 }.count
        return Double(opaque) / Double(side * side)
    }

    func image(
        for key: String, glyph: Bool = false, pixelSize: Int,
        load: @escaping @MainActor () async -> Data?
    ) async -> UIImage? {
        if let image = cached(for: key) { return image }
        if let task = pending[key] { return await task.value }
        let task = Task<UIImage?, Never> {
            if let png = await SongProviderPNGCache.shared.data(for: key),
                let image = await Self.decode(png, pixelSize: pixelSize)
            {
                return image
            }
            guard let data = await load() else { return nil }
            let decoded = await Self.decode(data, pixelSize: pixelSize)
            // Older servers only expose SVG; PNG glyphs never need a web view.
            let image: UIImage?
            if let decoded {
                image = decoded
            } else if !glyph {
                image = await SongProviderSVGRenderer().image(data)
            } else {
                image = nil
            }
            if let image {
                let png = await Task.detached(priority: .utility) { image.pngData() }.value
                if let png { await SongProviderPNGCache.shared.save(png, for: key) }
            }
            return image
        }
        pending[key] = task
        let image = await task.value
        pending[key] = nil
        if let image { images.setObject(image, forKey: key as NSString, cost: pixelSize * pixelSize * 4) }
        return image
    }

    private nonisolated static func decode(_ data: Data, pixelSize: Int) async -> UIImage? {
        await Task<UIImage?, Never>.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: pixelSize,
                        kCGImageSourceShouldCacheImmediately: true,
                    ] as CFDictionary)
            else { return nil }
            return UIImage(cgImage: image)
        }.value
    }
}

private actor SongProviderPNGCache {
    static let shared = SongProviderPNGCache()
    private let directory = URL.cachesDirectory.appending(path: "ProviderPNGs", directoryHint: .isDirectory)

    func data(for key: String) -> Data? {
        try? Data(contentsOf: directory.appending(path: key + ".png"))
    }

    func save(_ data: Data, for key: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: key + ".png"), options: .atomic)
        } catch {
            // An unavailable cache must not hide an already decoded source mark.
        }
    }
}

@MainActor
private final class SongProviderSVGRenderer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<UIImage?, Never>?
    private var timeout: Task<Void, Never>?

    func image(_ data: Data) async -> UIImage? {
        guard let svg = String(data: data, encoding: .utf8), svg.contains("<svg") else { return nil }
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 80, height: 80), configuration: configuration)
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        webView = view
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.finish(nil)
            }
            view.loadHTMLString(
                """
                <html><head><meta name="viewport" content="width=80,initial-scale=1">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
                <style>html,body{margin:0;width:80px;height:80px;overflow:hidden;background:transparent}svg{width:100%;height:100%}</style>
                </head><body>\(svg)</body></html>
                """, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.takeSnapshot(with: nil) { [weak self] image, _ in
            self?.finish(image)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(nil) }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) { finish(nil) }

    private func finish(_ image: UIImage?) {
        timeout?.cancel()
        timeout = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        let waiting = continuation
        continuation = nil
        waiting?.resume(returning: image)
    }
}

#Preview("Save states") {
    HStack(spacing: 20) {
        SongSaveGlyph(isSaved: true)
        SongSaveGlyph(isSaved: true, keep: .init(state: .inProgress, progress: nil))
        SongSaveGlyph(isSaved: true, keep: .init(state: .inProgress, progress: 0.65))
        SongSaveGlyph(isSaved: true, keep: .init(state: .kept, progress: nil))
    }
    .foregroundStyle(SongbirdColor.accent)
    .padding(20)
}
