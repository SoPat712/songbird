import ServerKit
import SongbirdModels
import SwiftUI

/// The services' logos for a list in a menu, whose rows can only show pictures.
@MainActor
@Observable
final class ServiceMenuMarks {
    private var pictures: [String: UIImage] = [:]

    /// A music note until the logo is there.
    func mark(of provider: AllstarrProvider) -> Image {
        pictures[provider.id].map(Image.init(uiImage:)) ?? Image(systemName: "music.note")
    }

    func load(_ providers: [AllstarrProvider], from store: ItemFactsStore?) async {
        guard let store else { return }
        for provider in providers where pictures[provider.id] == nil {
            for isGlyph in [true, false] {
                guard let key = store.providerIconCacheKey(provider, glyph: isGlyph, pixelSize: MenuMark.pixelSize),
                    let image = await SongProviderIconCache.shared.image(
                        for: key, glyph: isGlyph, pixelSize: MenuMark.pixelSize,
                        load: { await store.providerIcon(provider, glyph: isGlyph, pixelSize: MenuMark.pixelSize) })
                else { continue }
                pictures[provider.id] = MenuMark.image(image, isGlyph: isGlyph)
                break
            }
        }
    }

    func forget() { pictures = [:] }
}

/// A service's logo at the size of a menu's symbols: a menu shows a picture at the size it has.
@MainActor
private enum MenuMark {
    private static let side: CGFloat = 22
    static let pixelSize = Int(side * 3)

    static func image(_ logo: UIImage, isGlyph: Bool) -> UIImage {
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let scale = min(side / logo.size.width, side / logo.size.height)
        let size = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
        let drawn = UIGraphicsImageRenderer(bounds: bounds).image { _ in
            if !isGlyph { UIBezierPath(roundedRect: bounds, cornerRadius: side * 0.225).addClip() }
            logo.draw(
                in: CGRect(
                    x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        return drawn.withRenderingMode(isGlyph ? .alwaysTemplate : .alwaysOriginal)
    }
}
