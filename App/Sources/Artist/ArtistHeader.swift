import DesignSystem
import SongbirdModels
import SwiftUI

/// The top of an artist's page: `DetailHeader` around a round photo.
struct ArtistHeader<Buttons: View, Services: View>: View {
    let name: String
    let photo: ArtistPhoto
    let facts: String
    let isLoadingFacts: Bool
    @ViewBuilder let buttons: Buttons
    @ViewBuilder let services: Services

    var body: some View {
        DetailHeader(covers: photo.groundCovers, openedFrom: photo.openedFrom, shape: .round) {
            ArtistPhotoView(photo: photo)
        } details: {
            VStack(spacing: 4) {
                DetailTitle(title: name)
                DetailFacts(facts: facts, isLoading: isLoadingFacts)
            }
            .fixedSize(horizontal: false, vertical: true)
        } actions: {
            ArtistHeaderActions(buttons: buttons, services: services)
        }
    }
}

private struct ArtistHeaderActions<Buttons: View, Services: View>: View {
    let buttons: Buttons
    let services: Services
    @Environment(\.detailAlignment) private var alignment

    var body: some View {
        VStack(alignment: alignment, spacing: 0) {
            buttons
            services
                .foregroundStyle(Color.primary.dimmed(0.75))
                .padding(.top, 6)
        }
    }
}

/// What stands in the circle: the artist's photo or, without one, covers of the artist's albums.
struct ArtistPhoto: Equatable {
    let url: URL?
    /// The photo as the tile had it that opened the page.
    var openedFrom: URL?
    /// The albums' covers; nil while they aren't known.
    let albumCovers: [URL]?

    /// Asks for the newest address: a server that turned out to have no picture there has none.
    @MainActor var isThere: Bool { ArtworkPipeline.shared.currentCover(url) != nil }

    /// What the ground behind it takes its colors from.
    @MainActor var groundCovers: [URL]? { isThere ? url.map { [$0] } : albumCovers }
}

struct ArtistPhotoView: View {
    let photo: ArtistPhoto
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the heads are in the photo, which the circle is moved to: the middle of a tall photo is often a shirt.
    @State private var face: ArtworkFace?

    var body: some View {
        if photo.isThere {
            ArtworkImage(
                url: photo.url, openedFrom: photo.openedFrom, cornerRadius: 0, placeholder: .person, alignment: .top,
                focus: (face ?? ArtworkFace.known(for: photo.url) ?? nil)?.middle
            )
            .task(id: photo.url) {
                // A photo looked at before is framed from the start; a new one settles once it has been looked at.
                let isKnown = ArtworkFace.known(for: photo.url) != nil
                let found = await ArtworkFace.load(from: photo.url)
                guard !Task.isCancelled else { return }
                withAnimation(isKnown || reduceMotion ? nil : SongbirdMotion.large) { face = found }
            }
        } else if let covers = photo.albumCovers {
            if covers.isEmpty {
                ArtworkImage(url: nil, cornerRadius: 0, placeholder: .person)
            } else {
                ArtistAlbumCovers(urls: covers)
            }
        } else {
            Color(.tertiarySystemFill)
        }
    }
}

/// One to four covers sharing a square.
private struct ArtistAlbumCovers: View {
    let urls: [URL]

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                cover(0)
                if urls.count == 4 { cover(2) }
            }
            if urls.count > 1 {
                VStack(spacing: 0) {
                    cover(1)
                    if urls.count > 2 { cover(urls.count - 1) }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func cover(_ index: Int) -> some View {
        ArtworkImage(url: urls[index], cornerRadius: 0, placeholder: .album)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// An artist's star, where there is no Follow.
struct ArtistFavoriteAction {
    let isFavorite: Bool
    /// It isn't known yet, or is being saved.
    let isBusy: Bool
    let toggle: @MainActor () -> Void
}

struct ArtistFavoriteButton: View {
    let action: ArtistFavoriteAction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isFavorite = action.isFavorite
        let text = isFavorite ? String(localized: "Unfavorite") : String(localized: "Favorite")
        Button(action: action.toggle) {
            DetailButtonLabel(text: text, systemImage: isFavorite ? "star.fill" : "star")
                .contentTransition(.symbolEffect(.replace))
                .animation(reduceMotion ? nil : SongbirdMotion.small, value: isFavorite)
        }
        .detailButton()
        .disabled(action.isBusy)
        .accessibilityLabel(text)
    }
}
