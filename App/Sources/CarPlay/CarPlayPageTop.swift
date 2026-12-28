import CarPlay
import UIKit

/// The top of an album's, playlist's, mix's or artist's page: its cover, its name, what is in it, and Play and
/// Shuffle. Cars on an iOS before 26.4 have no such header and start the list with two rows instead.
@MainActor
final class CarPlayPageTop: CarPlayPictured {
    struct Facts: Equatable {
        var title: String
        var subtitle: String?
        var detail: String?
        var covers: [URL]
    }

    let pictureSize = CarPlayPictureSize.page
    private(set) var cover: CarPlayCover?
    /// Play, and with true Shuffle; set by the page, which knows its songs.
    var play: (@MainActor (_ shuffled: Bool) -> Void)?
    /// The rows that stand in for the header.
    private(set) var rows: [CarPlayRow] = []
    private let context: CarPlayContext
    private weak var template: CPListTemplate?
    private var facts: Facts
    private var picture: UIImage?

    init(_ facts: Facts, context: CarPlayContext) {
        self.facts = facts
        self.context = context
        (picture, cover) = context.picture(.artwork(facts.covers), size: .page)
        if #unavailable(iOS 26.4) {
            rows = [(Self.playTitle, "play.fill", false), (Self.shuffleTitle, "shuffle", true)]
                .map { title, symbol, shuffles in
                    context.row(title, image: .symbol(symbol)) { [weak self] done in
                        self?.play?(shuffles)
                        done()
                    }
                }
        }
    }

    func attach(to template: CPListTemplate) {
        guard self.template == nil else { return }
        self.template = template
        render()
        if cover != nil { context.artwork.load([self]) }
    }

    func update(_ facts: Facts) {
        guard facts != self.facts else { return }
        if facts.covers != self.facts.covers {
            (picture, cover) = context.picture(.artwork(facts.covers), size: .page)
            if cover != nil { context.artwork.load([self]) }
        }
        self.facts = facts
        render()
    }

    func show(_ picture: UIImage) {
        self.picture = picture
        cover = nil
        render()
    }

    private func render() {
        guard #available(iOS 26.4, *), let template else { return }
        let header = CPListTemplateDetailsHeader(
            thumbnail: CPThumbnailImage(image: picture ?? context.artwork.placeholder(.page)),
            title: facts.title, subtitle: facts.subtitle,
            bodyVariants: facts.detail.map { [NSAttributedString(string: $0)] } ?? [],
            actionButtons: [
                button(Self.playTitle, "play.fill", shuffles: false),
                button(Self.shuffleTitle, "shuffle", shuffles: true),
            ].compactMap { $0 })
        header.wantsAdaptiveBackgroundStyle = true
        template.listHeader = header
    }

    private func button(_ title: String, _ symbol: String, shuffles: Bool) -> CPButton? {
        guard let image = UIImage(systemName: symbol) else { return nil }
        let button = CPButton(image: image) { [weak self] _ in self?.play?(shuffles) }
        button.title = title
        return button
    }

    private static let playTitle = String(localized: "Play")
    private static let shuffleTitle = String(localized: "Shuffle")
}
