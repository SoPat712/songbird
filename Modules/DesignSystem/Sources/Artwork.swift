import SongbirdModels
import SwiftUI

/// What stands in for a cover that doesn't exist: a quiet grey tile with a mark that says what is missing.
/// Before that music got two colors of its own, which could pass for a real cover.
public enum ArtworkPlaceholder: Sendable {
    /// A song, a playlist or a mix: a note.
    case music
    /// An album: a disc.
    case album
    /// An artist: a person, like a contact without a picture.
    case person

    var symbol: String {
        switch self {
        case .music: "music.note"
        case .album: "opticaldisc.fill"
        case .person: "person.fill"
        }
    }

    /// The mark's size as a share of the tile's shorter side.
    var scale: CGFloat {
        switch self {
        case .music: 0.3
        case .album: 0.46
        case .person: 0.5
        }
    }
}

#if DEBUG
/// `-SongbirdDebugNoCovers N`: every Nth cover is treated as if the server had named none, to see the stand-ins
/// on real screens.
enum ArtworkPlaceholderDebug {
    private static let dropsEvery = UserDefaults.standard.integer(forKey: "SongbirdDebugNoCovers")

    static func drops(_ url: URL?) -> Bool {
        guard dropsEvery > 0, let url else { return false }
        // A stable hash (FNV-1a); `hashValue` changes on every launch.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in url.path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash % UInt64(dropsEvery) == 0
    }
}

/// `-SongbirdDebugCoverLog YES`: prints when a large cover (over 700 pixels) has nothing to show and how long its
/// picture takes, to find covers that blink on the device.
enum ArtworkWaitDebug {
    static let isOn = UserDefaults.standard.bool(forKey: "SongbirdDebugCoverLog")

    static func note(_ text: String, pixels: Int) {
        guard isOn, pixels > 700 else { return }
        print(
            "COVERLOG \(String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))) \(text)"
        )
    }
}
#endif

/// Album or song artwork from a URL: cached in memory and on disk, with a soft placeholder while
/// loading and when there is no art. Fills its frame (aspect fill) and clips to `cornerRadius`.
public struct ArtworkImage: View {
    let url: URL?
    let cornerRadius: CGFloat
    let placeholder: ArtworkPlaceholder
    let alignment: Alignment
    /// The library item the cover belongs to, an album's id say. Where the page that loaded it had no cover for it,
    /// the cover shows once the server names one (`CoverVersions`).
    let item: String?
    /// The same cover as the tile or row showed it that opened the page, maybe under another address. It shows until this
    /// one's own picture has loaded, where an empty tile stood in the place of a cover that had just been on screen.
    let openedFrom: URL?
    /// The part of the picture to have in the middle, as fractions of its size, where the frame can't hold all of it.
    let focus: CGPoint?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loadedImage: ArtworkDecodedImage?
    @State private var loadedRequest: ArtworkImageRequest?
    /// Whose cover the image on screen is (`item`), so a new address for the same album or song keeps it up.
    @State private var loadedItem: String?
    /// The cover that couldn't load, so it shows the note instead of loading forever.
    @State private var failedURL: URL?

    /// Creates artwork that fills the available frame.
    public init(
        url: URL?, item: String? = nil, openedFrom: URL? = nil, cornerRadius: CGFloat = SongbirdRadius.cover,
        placeholder: ArtworkPlaceholder = .music, alignment: Alignment = .center, focus: CGPoint? = nil
    ) {
        self.url = url
        self.cornerRadius = cornerRadius
        self.placeholder = placeholder
        self.alignment = alignment
        self.focus = focus
        self.item = item
        self.openedFrom = openedFrom
    }

    public var body: some View {
        // The newest version of the cover: a page keeps the address it loaded, and the cover may have changed on
        // the server since. Read here, so the view is asked again when one does.
        #if DEBUG
        let isDropped = ArtworkPlaceholderDebug.drops(url)
        #else
        let isDropped = false
        #endif
        let source = isDropped ? nil : ArtworkPipeline.shared.currentCover(url, item: item)
        GeometryReader { geometry in
            let request = ArtworkImageRequest(
                url: source, size: geometry.size, scale: displayScale,
                authorizationRevision: ArtworkPipeline.shared.requestRevision(for: source)
            )
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            // Recreated rows need a memory hit before their loading task is scheduled.
            let cachedImage = ArtworkPipeline.shared.cachedImage(for: request)
            let ownImage = cachedImage ?? (holds(request) ? loadedImage : nil)
            let image =
                ownImage ?? openedFrom.flatMap { ArtworkPipeline.shared.decodedImage(of: $0, near: request.pixelSize) }
            let usesCachedFirstFrame = image != nil && loadedRequest != request
            ZStack {
                Color(.tertiarySystemFill)
                if let image {
                    Image(decorative: image.image, scale: displayScale)
                        .resizable()
                        .scaledToFill()
                        .offset(
                            focus.map {
                                ArtworkFocus.offset(
                                    to: $0, of: CGSize(width: image.image.width, height: image.image.height),
                                    in: geometry.size)
                            } ?? .zero
                        )
                        .frame(
                            width: geometry.size.width, height: geometry.size.height,
                            alignment: focus == nil ? alignment : .center
                        )
                        .transition(usesCachedFirstFrame ? .identity : .opacity)
                } else if request.url != nil, failedURL != request.url, !reduceMotion {
                    // On its way: a soft sweep says so, rather than the note that means there's no art.
                    ArtworkShimmer()
                        .transition(.opacity)
                } else {
                    // No cover: the grey tile under it and a mark for what is missing (`ArtworkPlaceholder`).
                    Image(systemName: placeholder.symbol)
                        .font(.system(size: max(0, min(geometry.size.width, geometry.size.height)) * placeholder.scale))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color(.separator), lineWidth: 0.5) }
            .task(id: request) {
                await load(request)
            }
        }
        .accessibilityHidden(true)
    }

    /// Whether the image on screen is the request's cover: the same address, an earlier version of the same cover,
    /// or the cover of the same album or song under another address, which stays until the new one has loaded. A
    /// song's own details often name its cover by a different address than the list it was queued from, just after
    /// it starts; the player's cover went blank and shimmered for most of a second over the same picture.
    private func holds(_ request: ArtworkImageRequest) -> Bool {
        loadedRequest?.url == request.url || CoverVersions.isSameCover(loadedRequest?.url, request.url)
            || (item != nil && loadedItem == item && request.url != nil)
    }

    private func load(_ request: ArtworkImageRequest) async {
        if !holds(request) {
            loadedImage = nil
            loadedRequest = nil
            loadedItem = nil
        }
        guard let url = request.url, request.pixelSize > 0 else { return }
        if let cached = ArtworkPipeline.shared.cachedImage(for: request) {
            loadedImage = cached
            loadedRequest = request
            loadedItem = item
            return
        }
        // A failure that asking again could mend is asked again for as long as the cover is on screen: the view's
        // task ends when it scrolls away.
        var failures = 0
        while !Task.isCancelled {
            guard let error = await fetch(url, for: request, wasHeld: holds(request)) else { return }
            failures += 1
            // A failed one stops shimmering and shows the note.
            failedURL = url
            guard ArtworkRetry.isWorthRetrying(error) else { return }
            try? await Task.sleep(for: ArtworkRetry.delay(afterFailures: failures))
        }
    }

    /// Loads and shows the cover. Nil once it shows, or once the request was cancelled, which keeps the placeholder
    /// or an already loaded size.
    private func fetch(_ url: URL, for request: ArtworkImageRequest, wasHeld: Bool) async -> (any Error)? {
        #if DEBUG
        let waitStart = Date()
        ArtworkWaitDebug.note(
            "wait \(url.absoluteString.suffix(70)) px \(request.pixelSize) \(wasHeld ? "showing the old picture" : "EMPTY")",
            pixels: request.pixelSize)
        #endif
        // The same picture, only sharper, takes its place at once: in a fade both are see-through for a moment, and the
        // cover turned grey. Asked before the new one is in memory too.
        let showsSamePicture =
            loadedImage == nil
            ? openedFrom.flatMap { ArtworkPipeline.shared.decodedImage(of: $0, near: request.pixelSize) } != nil
            : loadedRequest?.url == request.url
        do {
            let image = try await ArtworkPipeline.shared.image(for: url, pixelSize: request.pixelSize)
            try Task.checkCancellation()
            #if DEBUG
            ArtworkWaitDebug.note(
                "loaded \(url.lastPathComponent) after \(Int(Date().timeIntervalSince(waitStart) * 1000)) ms",
                pixels: request.pixelSize)
            #endif
            withAnimation(reduceMotion || showsSamePicture ? nil : .easeIn(duration: 0.2)) {
                loadedImage = image
                loadedRequest = request
                loadedItem = item
            }
            failedURL = nil
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            // The newest version couldn't be fetched, offline say: the version the page came with is still a cover.
            if let given = self.url, given != url,
                let image = try? await ArtworkPipeline.shared.image(
                    for: given, pixelSize: request.pixelSize, asGiven: true),
                !Task.isCancelled
            {
                loadedImage = image
                loadedRequest = request
                loadedItem = item
                return nil
            }
            return Task.isCancelled ? nil : error
        }
    }
}

/// A soft highlight that sweeps across a cover while it loads, and only while the cover is on screen.
private struct ArtworkShimmer: View {
    var body: some View {
        OnScreenOnly { ArtworkShimmerBand() }
            .allowsHitTesting(false)
    }
}

private struct ArtworkShimmerBand: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var isSweeping = false

    var body: some View {
        GeometryReader { geometry in
            let band = max(1, geometry.size.width * 0.7)
            LinearGradient(
                colors: [.clear, .white.opacity(colorScheme == .dark ? 0.08 : 0.45), .clear],
                startPoint: .leading, endPoint: .trailing
            )
            .frame(width: band)
            .offset(x: isSweeping ? geometry.size.width : -band)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: false)) { isSweeping = true }
        }
    }
}

/// Colors sampled from artwork for "artwork on stage" surfaces (album header, Now Playing).
public struct ArtworkPalette: Equatable, Sendable {
    /// The dominant color, adjusted for readable text behind the header.
    public var background: Color
    /// Text on `background`.
    public var primaryText: Color
    /// Secondary text on `background`.
    public var secondaryText: Color
    /// Whether `background` is dark (pick light status bar and controls).
    public var isDark: Bool
    /// How light the artwork is toward its left and right side, in eighths from its top to its foot: a page's status bar
    /// and buttons lie there. Empty where the artwork itself isn't known.
    private var sides: [Double]

    /// Creates a palette with text colors suited to its background.
    public init(background: Color, primaryText: Color, secondaryText: Color, isDark: Bool) {
        self.init(
            background: background, primaryText: primaryText, secondaryText: secondaryText, isDark: isDark, sides: [])
    }

    /// Creates the palette of artwork whose parts can differ from its dominant color.
    init(background: Color, primaryText: Color, secondaryText: Color, isDark: Bool, sides: [Double]) {
        self.background = background
        self.primaryText = primaryText
        self.secondaryText = secondaryText
        self.isDark = isDark
        self.sides = sides
    }

    /// Whether what lies on the artwork's sides in this eighth, counted from the top, needs to be light.
    public func isDark(inEighth eighth: Int) -> Bool {
        // Below this white text has the better contrast, above it black.
        sides.indices.contains(eighth) ? sides[eighth] < 0.18 : isDark
    }

    /// The palette of four covers drawn as one picture, two above two: the first one's colors, and each part as light as
    /// the covers drawn there. A cover that couldn't be loaded counts for nothing.
    public static func mosaic(_ covers: [ArtworkPalette?]) -> ArtworkPalette? {
        guard var palette = covers.lazy.compactMap({ $0 }).first else { return nil }
        guard covers.count == 4 else { return palette }
        let rows = [covers[0...1], covers[2...3]].map { row in
            let sides = row.compactMap { $0?.sides }.filter { $0.count == 8 }
            return (0..<4).map { quarter -> Double? in
                guard !sides.isEmpty else { return nil }
                return sides.reduce(0) { $0 + ($1[quarter * 2] + $1[quarter * 2 + 1]) / 2 } / Double(sides.count)
            }
        }
        let known = rows.joined().compactMap { $0 }
        palette.sides = known.count == 8 ? known : []
        return palette
    }

    /// Loads (from the same cache as ArtworkImage) and samples the artwork; nil without art.
    public static func load(from url: URL?) async -> ArtworkPalette? {
        guard let url else { return nil }
        return try? await ArtworkPipeline.shared.palette(for: url)
    }

    /// The palette `load(from:)` already sampled for this cover, without loading anything.
    @MainActor
    public static func cached(for url: URL?) -> ArtworkPalette? {
        guard let url else { return nil }
        return ArtworkPipeline.shared.cachedPalette(for: url)
    }

    /// The cover's colors without loading anything, sampled now where a picture of it is in memory at any size: a page
    /// opened from a cover's tile starts in the cover's colors.
    @MainActor
    public static func known(for url: URL?) -> ArtworkPalette? {
        guard let url else { return nil }
        return ArtworkPipeline.shared.knownPalette(for: url)
    }
}

/// Lossless quality and optional resolution chips; nothing for lossy files.
public struct QualityBadge: View {
    let quality: AudioQuality
    let isInLine: Bool

    @ScaledMetric(relativeTo: .caption2) private var lineHeight: CGFloat = 14

    /// Creates quality chips for lossless audio.
    /// - Parameter isInLine: At the end of a line of facts: the word alone, on a fainter chip. VoiceOver says the rest.
    public init(_ quality: AudioQuality, isInLine: Bool = false) {
        self.quality = quality
        self.isInLine = isInLine
    }

    public var body: some View {
        if let badge = quality.badge {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    chips(badge)
                }
                .fixedSize()
                VStack(alignment: .leading, spacing: 6) {
                    chips(badge)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText(badge))
        }
    }

    @ViewBuilder
    private func chips(_ badge: String) -> some View {
        chip(badge)
        if !isInLine, let bitDepth = quality.bitDepth, let sampleRateText {
            chip("\(bitDepth)-bit/\(sampleRateText) kHz")
        }
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.caption2.bold())
            .frame(minHeight: lineHeight)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .padding(1)
            .background(.foreground.opacity(isInLine ? 0.1 : 0.2), in: .rect(cornerRadius: SongbirdRadius.chip))
            .overlay {
                RoundedRectangle(cornerRadius: SongbirdRadius.chip)
                    .strokeBorder(.foreground.opacity(isInLine ? 0.12 : 0.25), lineWidth: 1)
            }
    }

    private var sampleRateText: String? {
        guard let sampleRate = quality.sampleRate else { return nil }
        return (Double(sampleRate) / 1_000).formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
    }

    private func accessibilityText(_ badge: String) -> String {
        guard let bitDepth = quality.bitDepth, let sampleRateText else { return badge }
        return "\(badge), \(bitDepth)-bit, \(sampleRateText) kilohertz"
    }
}

/// The small "E" explicit marker shown after a song title.
public struct ExplicitBadge: View {
    @ScaledMetric(relativeTo: .caption2) private var fontSize: CGFloat = 9
    @ScaledMetric(relativeTo: .caption2) private var lineHeight: CGFloat = 13
    // Grows with the letter: a fixed margin made a tall, thin column of the badge at the largest text sizes.
    @ScaledMetric(relativeTo: .caption2) private var margin: CGFloat = 3

    /// Creates an explicit-content marker.
    public init() {}

    public var body: some View {
        Text("E")
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, margin)
            .frame(minHeight: lineHeight)
            .background(Color(.systemGray), in: .rect(cornerRadius: margin))
            .accessibilityLabel("Explicit")
    }
}

#Preview("Artwork and badges") {
    VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .bottom, spacing: 16) {
            ArtworkImage(url: nil)
                .frame(width: 140, height: 140)
            ArtworkImage(url: nil, cornerRadius: 21)
                .frame(width: 42, height: 42)
        }
        QualityBadge(AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000))
            .foregroundStyle(.white)
            .padding(12)
            .background(Color(red: 0.72, green: 0.23, blue: 0.33))
        QualityBadge(AudioQuality(codec: "flac", isLossless: true, bitDepth: 16, sampleRate: 44_100))
        HStack(spacing: 6) {
            Text("Two Moons Over Ohio")
                .font(.body.weight(.semibold))
            ExplicitBadge()
        }
    }
    .padding(20)
}

#Preview("Accessible badges") {
    VStack(alignment: .leading, spacing: 16) {
        QualityBadge(AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000))
        ExplicitBadge()
    }
    .padding(20)
    .environment(\.dynamicTypeSize, .accessibility5)
}
