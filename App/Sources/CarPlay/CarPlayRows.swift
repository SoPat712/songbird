import CarPlay
import CarPlayContent
import ServerKit
import SongbirdModels
import UIKit

/// The picture of something in a car list.
enum CarPlayRowImage {
    case none
    case symbol(String)
    /// A white symbol on a tile of its own color.
    case category(String, UIColor)
    case pastSearch
    case artwork([URL])
    case mix(AllstarrMix)
}

/// One thing a car list offers. The same entry can be a row, or a tile or a cover in a row of several.
struct CarPlayEntry {
    var title: String
    var detail: String?
    var image = CarPlayRowImage.none
    var key: CarPlayItemKey?
    /// Shown in a circle where the car allows it, as artists are.
    var isRound = false
    /// Whether it leads to another page.
    var opens = false
    var isEnabled = true
    /// Called with a tap; until it calls `done` CarPlay shows a spinner.
    let action: @MainActor (_ done: @escaping () -> Void) -> Void
}

/// The words over a row of tiles or covers, and the whole list a tap on them opens.
struct CarPlayHeading {
    let title: String
    var opens: (@MainActor (_ done: @escaping () -> Void) -> Void)?
}

/// An entry on the car's screen: gets its cover once that has loaded, and a mark while it plays.
@MainActor
final class CarPlayTile: CarPlayPictured {
    enum Place {
        case row(CPListItem)
        case tile(CPListImageRowItemCondensedElement)
        case cover(CPListImageRowItemRowElement)
    }

    let key: CarPlayItemKey?
    let cover: CarPlayCover?
    private let place: Place
    private let artwork: CarPlayArtwork
    private var picture: UIImage?

    init(_ place: Place, key: CarPlayItemKey?, picture: UIImage?, cover: CarPlayCover?, artwork: CarPlayArtwork) {
        self.place = place
        self.key = key
        self.picture = picture
        self.cover = cover
        self.artwork = artwork
    }

    var pictureSize: CarPlayPictureSize {
        switch place {
        case .row: .row
        case .tile: .tile
        case .cover: .cover
        }
    }

    func show(_ picture: UIImage) {
        self.picture = picture
        switch place {
        case .row(let item): item.setImage(picture)
        case .tile(let element): element.image = picture
        case .cover(let element): element.image = isPlaying ? artwork.playing(picture) : picture
        }
    }

    var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            switch place {
            case .row(let item): item.isPlaying = isPlaying
            case .tile(let element): element.accessorySymbolName = isPlaying ? "waveform" : nil
            case .cover: if let picture { show(picture) }
            }
        }
    }
}

/// A row of a car list, with the entry it shows, or the several of a row of tiles or covers.
struct CarPlayRow {
    let item: any CPListTemplateItem
    let tiles: [CarPlayTile]
    var isShelf = false
}

struct CarPlayListSection {
    var header: String?
    var rows: [CarPlayRow]

    /// Among which entries only one is marked as playing: the section's rows, and each row of tiles by itself.
    @MainActor var groups: [[CarPlayTile]] {
        [rows.filter { !$0.isShelf }.flatMap(\.tiles)] + rows.filter(\.isShelf).map(\.tiles)
    }
}

extension CarPlayContext {
    /// As many covers as the car takes in one row.
    static var coversInRow: Int { Int(CPMaximumNumberOfGridImages) }

    func row(_ entry: CarPlayEntry) -> CarPlayRow {
        let (picture, cover) = picture(entry.image, of: entry.key, size: .row)
        let item = CPListItem(
            text: entry.title, detailText: entry.detail, image: picture, accessoryImage: nil,
            accessoryType: entry.opens ? .disclosureIndicator : .none
        )
        item.playingIndicatorLocation = .trailing
        item.isEnabled = entry.isEnabled
        let action = entry.action
        item.handler = { _, completion in action(completion) }
        return CarPlayRow(
            item: item,
            tiles: [CarPlayTile(.row(item), key: entry.key, picture: picture, cover: cover, artwork: artwork)])
    }

    /// A list row. `action` receives the row's completion; until it's called CarPlay shows a spinner on the row.
    func row(
        _ text: String, detail: String? = nil, image: CarPlayRowImage = .none, key: CarPlayItemKey? = nil,
        opens: Bool = false, isEnabled: Bool = true,
        action: @escaping @MainActor (_ done: @escaping () -> Void) -> Void
    ) -> CarPlayRow {
        row(
            CarPlayEntry(
                title: text, detail: detail, image: image, key: key, opens: opens, isEnabled: isEnabled, action: action)
        )
    }

    /// Small tiles with a picture and a name, two or more beside each other and as many lines as they need.
    func tiles(_ heading: CarPlayHeading?, _ entries: [CarPlayEntry]) -> CarPlayRow {
        var elements: [CPListImageRowItemCondensedElement] = []
        let tiles = entries.map { entry in
            let (picture, cover) = picture(entry.image, of: entry.key, size: .tile)
            let element = CPListImageRowItemCondensedElement(
                image: picture ?? artwork.placeholder(.tile), imageShape: entry.isRound ? .circular : .roundedRectangle,
                title: entry.title, subtitle: entry.detail, accessorySymbolName: nil)
            element.isEnabled = entry.isEnabled
            elements.append(element)
            return CarPlayTile(.tile(element), key: entry.key, picture: picture, cover: cover, artwork: artwork)
        }
        let item = CPListImageRowItem(
            text: heading?.title, condensedElements: elements, allowsMultipleLines: true)
        return shelf(item, heading, entries, tiles: tiles)
    }

    /// Covers beside each other in one line, with their names below.
    func covers(_ heading: CarPlayHeading, _ entries: [CarPlayEntry]) -> CarPlayRow {
        let entries = Array(entries.prefix(Self.coversInRow))
        var elements: [CPListImageRowItemRowElement] = []
        let tiles = entries.map { entry in
            let (picture, cover) = picture(entry.image, of: entry.key, size: .cover)
            let element = CPListImageRowItemRowElement(
                image: picture ?? artwork.placeholder(.cover), title: entry.title, subtitle: entry.detail)
            element.isEnabled = entry.isEnabled
            elements.append(element)
            return CarPlayTile(.cover(element), key: entry.key, picture: picture, cover: cover, artwork: artwork)
        }
        let item = CPListImageRowItem(text: heading.title, elements: elements, allowsMultipleLines: false)
        return shelf(item, heading, entries, tiles: tiles)
    }

    private func shelf(
        _ item: CPListImageRowItem, _ heading: CarPlayHeading?, _ entries: [CarPlayEntry], tiles: [CarPlayTile]
    ) -> CarPlayRow {
        if let opens = heading?.opens { item.handler = { _, completion in opens(completion) } }
        item.listImageRowHandler = { _, index, completion in
            guard entries.indices.contains(index) else { return completion() }
            entries[index].action(completion)
        }
        return CarPlayRow(item: item, tiles: tiles, isShelf: true)
    }

    /// The last row of a list cut off by the car's limit or still paging.
    func moreRow(action: @escaping @MainActor (_ done: @escaping () -> Void) -> Void) -> CarPlayRow {
        row(
            String(localized: "More…", comment: "Last row of a long CarPlay list; shows the next songs or albums."),
            opens: true, action: action)
    }

    /// What to show now, and the cover to load when that is only a placeholder. A cover already decoded shows at
    /// once, so lists rebuilt by a refresh don't flicker. `key` says whose cover it is when its address is missing.
    func picture(
        _ image: CarPlayRowImage, of key: CarPlayItemKey? = nil, size: CarPlayPictureSize
    ) -> (UIImage?, CarPlayCover?) {
        let cover: CarPlayCover
        switch image {
        case .none: return (nil, nil)
        case .symbol(let name): return (UIImage(systemName: name), nil)
        case .category(let symbol, let color): return (artwork.categoryTile(symbol, color: color, size: size), nil)
        case .pastSearch: return (artwork.searchTile, nil)
        case .artwork(let covers): cover = CarPlayCover(urls: covers, item: key?.libraryItem)
        case .mix(let summary):
            guard let connection = connection?.jellyfin, connection.isAllstarr else {
                return (artwork.placeholder(size), nil)
            }
            let request = MixArtworkRequest(
                source: ForYouSourceID(
                    accountID: accounts.currentAccountId, connection: connection,
                    capabilities: accounts.currentCapabilities
                ),
                summary: summary
            )
            cover = CarPlayCover(mix: CarPlayMixArtwork(request: request, connection: connection))
        }
        if let cached = artwork.cachedImage(for: cover, size: size) { return (cached, nil) }
        return (artwork.placeholder(size), cover)
    }
}

extension CarPlayItemKey {
    /// The server's item with a cover of its own; a mix is the app's.
    fileprivate var libraryItem: String? {
        switch self {
        case .song(let id), .collection(.album, let id), .collection(.playlist, let id), .collection(.artist, let id):
            id
        case .collection: nil
        }
    }
}
