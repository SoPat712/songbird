import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// Tiles of equal width in as many columns as the page has room for: two on a phone, four on its side and on a tablet.
/// Each row is as tall as its tallest tile, which grows with the text.
struct BrowseTileGrid: Layout {
    /// One column holds what two would break into single letters at the largest text sizes.
    let isAccessibilitySize: Bool
    var spacing: CGFloat = 12

    /// Even, so that Search's eight tiles always fill their rows.
    static func columns(in width: CGFloat, isAccessibilitySize: Bool) -> Int {
        let wide = width >= 600
        return isAccessibilitySize ? (wide ? 2 : 1) : (wide ? 4 : 2)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 360, height: 0)).width
        let heights = rowHeights(in: width, subviews: subviews)
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let columns = Self.columns(in: bounds.width, isAccessibilitySize: isAccessibilitySize)
        let width = tileWidth(in: bounds.width, columns: columns)
        var top = bounds.minY
        for (row, height) in rowHeights(in: bounds.width, subviews: subviews).enumerated() {
            for column in 0..<columns where row * columns + column < subviews.count {
                subviews[row * columns + column].place(
                    at: CGPoint(x: bounds.minX + CGFloat(column) * (width + spacing), y: top),
                    proposal: ProposedViewSize(width: width, height: height))
            }
            top += height + spacing
        }
    }

    private func tileWidth(in width: CGFloat, columns: Int) -> CGFloat {
        max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    private func rowHeights(in width: CGFloat, subviews: Subviews) -> [CGFloat] {
        let columns = Self.columns(in: width, isAccessibilitySize: isAccessibilitySize)
        let proposal = ProposedViewSize(width: tileWidth(in: width, columns: columns), height: nil)
        return stride(from: 0, to: subviews.count, by: columns).map { start in
            subviews[start..<min(start + columns, subviews.count)].map { $0.sizeThatFits(proposal).height }.max() ?? 0
        }
    }
}

/// A genre in its color with its instrument, or with a cover from the library where its name fits none.
struct GenreTile: View {
    let genre: MusicGenre
    let look: GenreTileLook
    var cover: URL?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var titleSize = 18

    var body: some View {
        name
            .foregroundStyle(.white)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            .minimumScaleFactor(0.75)
            .multilineTextAlignment(.leading)
            .padding(.leading, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 100, maxHeight: .infinity, alignment: .topLeading)
            .background { background }
            .clipShape(.rect(cornerRadius: SongbirdRadius.card))
            .contentShape(.rect(cornerRadius: SongbirdRadius.card))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(genre.title)
            .accessibilityHint("Browse songs in this genre")
    }

    /// A word wider than its line is broken in two before the text shrinks by itself, "Contempora-ry", so a name with
    /// a long word gets the tile's whole width, and a smaller size where that isn't enough. So does one that two short
    /// lines don't hold.
    @ViewBuilder private var name: some View {
        if longestWord(at: titleSize) <= Self.sureWidth, width(of: genre.title, at: titleSize) <= 2 * Self.sureWidth {
            Text(genre.title)
                .font(.system(size: titleSize, weight: .heavy))
                // Where a long name's lines end; the picture stands behind their ends at the most.
                .padding(.trailing, 40)
        } else {
            ViewThatFits(in: .horizontal) {
                ForEach([1, 0.88, 0.76, 0.66], id: \.self) { scale in
                    Text(genre.title)
                        .font(.system(size: titleSize * scale, weight: .heavy))
                        .frame(idealWidth: longestWord(at: titleSize * scale), maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.trailing, 12)
        }
    }

    /// What even the narrowest tile has room for beside its picture.
    private static let sureWidth: CGFloat = 86

    private func longestWord(at size: CGFloat) -> CGFloat {
        genre.title.split { $0.isWhitespace || $0 == "/" || $0 == "-" }.reduce(0) {
            max($0, width(of: String($1), at: size))
        }
    }

    private func width(of words: String, at size: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: size, weight: .heavy)
        return (words as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }

    private var background: some View {
        look.color.gradient
            .overlay(alignment: .bottomLeading) {
                // On a tile narrower than the pictures were made for, a little of the picture goes past the edge
                // instead of under the name's second line.
                picture.frame(minWidth: 180, maxWidth: .infinity, alignment: .trailing)
            }
            .accessibilityHidden(true)
    }

    private var picture: some View {
        Group {
            if let instrument = look.instrument {
                // The picture has its tilt and its shadow in it and ends at the tile's corner, so that a page of
                // tiles is only pictures to draw.
                InstrumentPicture(instrument: instrument)
            } else if let cover {
                ArtworkImage(url: cover, cornerRadius: SongbirdRadius.chip, placeholder: .album)
                    // Its upper corner stays below the name's first line.
                    .frame(width: 72, height: 72)
                    .shadow(color: .black.opacity(0.35), radius: 4, x: -2, y: 4)
                    .rotationEffect(.degrees(16))
                    .offset(x: 10, y: 12)
                    .transition(.opacity)
            }
        }
    }
}

/// An instrument on its tile: there from the first frame when it has been unpacked before, else as soon as it is.
private struct InstrumentPicture: View {
    let instrument: GenreInstrument
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var picture: UIImage?

    init(instrument: GenreInstrument) {
        self.instrument = instrument
        _picture = State(initialValue: InstrumentPictures.shared.picture(of: instrument))
    }

    var body: some View {
        ZStack {
            if let picture {
                Image(uiImage: picture)
                    .flipsForRightToLeftLayoutDirection(true)
                    .transition(.opacity)
            }
        }
        .task(id: instrument) {
            let loaded = await InstrumentPictures.shared.load(instrument)
            guard !Task.isCancelled, let loaded, loaded !== picture else { return }
            withAnimation(reduceMotion || picture != nil ? nil : .easeOut(duration: 0.15)) { picture = loaded }
        }
    }
}

/// The instruments' pictures, unpacked away from the main thread. The system unpacks a catalog's picture when it is first
/// drawn, which took about 5 ms for each tile: 50 ms in one go as Search came up, and a late frame for every new row of
/// the Genres page.
@MainActor
final class InstrumentPictures {
    static let shared = InstrumentPictures()

    /// Emptied by the system when memory is short.
    private let ready = NSCache<NSString, UIImage>()
    private var loading: [GenreInstrument: Task<UIImage?, Never>] = [:]

    func picture(of instrument: GenreInstrument) -> UIImage? {
        ready.object(forKey: instrument.rawValue as NSString)
    }

    func load(_ instrument: GenreInstrument) async -> UIImage? {
        if let picture = picture(of: instrument) { return picture }
        let task =
            loading[instrument]
            ?? Task.detached(priority: .userInitiated) {
                await UIImage(named: "Instruments/\(instrument.rawValue)")?.byPreparingForDisplay()
            }
        loading[instrument] = task
        let picture = await task.value
        loading[instrument] = nil
        if let picture { ready.setObject(picture, forKey: instrument.rawValue as NSString) }
        return picture
    }

    /// Unpacks several at once, for tiles that come up together.
    func load(_ instruments: [GenreInstrument]) async {
        let tasks = Set(instruments).map { instrument in Task { await load(instrument) } }
        for task in tasks { _ = await task.value }
    }
}

/// A genre's tile that finds its cover itself, for the few that need one.
struct LibraryGenreTile: View {
    let genre: MusicGenre
    let look: GenreTileLook
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cover: URL?

    var body: some View {
        GenreTile(genre: genre, look: look, cover: cover)
            .task(id: accounts?.currentLibrarySource) {
                guard look.instrument == nil, let accounts, let connection = accounts.currentMusicConnection else {
                    return
                }
                let found = await GenreCovers.shared.cover(
                    of: genre, library: connection.musicLibrary, source: accounts.currentLibrarySource)
                guard !Task.isCancelled, cover != found else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { cover = found }
            }
    }
}

/// The covers of genres without an instrument, each asked for once while the app runs: a genre's songs come in a new
/// random order every time, and its tile should stay the same.
@MainActor
final class GenreCovers {
    static let shared = GenreCovers()

    private struct Key: Hashable {
        let source: LibrarySourceID
        let genre: MusicGenre
    }
    private var covers: [Key: URL] = [:]

    func cover(of genre: MusicGenre, library: any MusicLibraryBrowsing, source: LibrarySourceID) async -> URL? {
        let key = Key(source: source, genre: genre)
        if let cover = covers[key] { return cover }
        // A few, since a song doesn't have to have a cover.
        let songs = try? await library.genreSongs(named: genre.name, limit: 5)
        let cover = songs?.lazy.compactMap(\.track.artworkURL).first
        covers[key] = cover
        return cover
    }
}

/// A decade in the row over the genres.
struct DecadeTile: View {
    let decade: Decade
    let color: BrowseTileColor
    /// The row has room for all of them and shares its width out, instead of scrolling.
    var fillsRow = false
    @ScaledMetric(relativeTo: .title2) private var titleSize = 22

    var body: some View {
        Text(decade.title)
            .font(.system(size: titleSize, weight: .heavy))
            .foregroundStyle(.white)
            .fixedSize()
            .padding(.horizontal, fillsRow ? 10 : 17)
            .padding(.vertical, 8)
            .frame(maxWidth: fillsRow ? .infinity : nil, minHeight: 52)
            .background { color.gradient }
            .clipShape(.rect(cornerRadius: 14))
            .contentShape(.rect(cornerRadius: 14))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(decade.startYear.formatted(.number.grouping(.never)))s")
            .accessibilityHint("Browse albums from this decade")
    }
}

extension BrowseTileColor {
    /// The decades' colors in the order of the row, the newest first.
    static let decades: [Self] = [.indigo, .emerald, .crimson, .orange, .pink, .teal, .violet, .gold]

    var gradient: LinearGradient {
        LinearGradient(
            stops: [.init(color: Self.color(start), location: 0.48), .init(color: Self.color(end), location: 1)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static func color(_ rgb: UInt32) -> Color {
        Color(
            red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}
