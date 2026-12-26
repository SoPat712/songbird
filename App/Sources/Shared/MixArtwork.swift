import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The rendered mix cover, falling back to song artwork when it cannot load.
struct MixArtwork: View {
    let summary: AllstarrMix
    var cornerRadius: CGFloat = 0
    var palette: Binding<ArtworkPalette?>? = nil
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var coverURLs: [URL] = []
    @State private var loadedRequest: MixArtworkRequest?

    var body: some View {
        let request = MixArtworkRequest(source: source, summary: summary)
        // Covers this mix was drawn with before are there in the first frame. Its card is built again when the page
        // changes between its layouts, in sight when the player closes after a turn of the phone, and showed the
        // shimmer until its task had run.
        let covers = loadedRequest == request ? coverURLs : MixArtworkCache.shared.known(for: request)
        // The covers fade in over the shimmer in place; covers already loaded just appear.
        PlaylistMosaic(urls: covers ?? [])
            .clipShape(.rect(cornerRadius: cornerRadius))
            .revealSlot(0, over: placeholder, rises: false)
            .placeholderReveal(isPlaceholder: summary.state == .ready && covers == nil)
            .accessibilityHidden(true)
            .task(id: request) {
                #if DEBUG
                // `-SongbirdDebugCovers`: the sample mixes are on no server that could be asked for their songs.
                if let samples = SampleCovers.mix(id: summary.id) {
                    coverURLs = samples
                    loadedRequest = request
                    palette?.wrappedValue = await MixArtworkCache.palette(for: samples)
                    return
                }
                #endif
                // A color found before is there at once.
                palette?.wrappedValue = MixArtworkCache.knownPalette(for: covers ?? [])
                guard let accounts, let connection = accounts.currentConnection,
                    request.source.supportsMixes
                else {
                    coverURLs = []
                    loadedRequest = request
                    return
                }
                await AccountResponseCache.shared.use(accounts)
                guard !Task.isCancelled, source == request.source else { return }
                let covers = await MixArtworkCache.shared.covers(
                    for: request, connection: connection, capabilities: accounts.currentCapabilities
                )
                guard !Task.isCancelled, source == request.source else { return }
                MixArtworkCache.shared.keep(covers, for: request)
                coverURLs = covers
                loadedRequest = request
                if let palette {
                    let loaded = await MixArtworkCache.palette(for: covers)
                    guard !Task.isCancelled, source == request.source else { return }
                    palette.wrappedValue = loaded
                }
            }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Color(.tertiarySystemFill))
            .shimmering()
    }

    private var source: ForYouSourceID {
        ForYouSourceID(
            accountID: accounts?.currentAccountId, connection: accounts?.currentConnection,
            capabilities: accounts?.currentCapabilities
        )
    }
}

struct MixArtworkRequest: Hashable, Sendable {
    let source: ForYouSourceID
    let summary: AllstarrMix

    var responseKey: String {
        "mix-artwork:v1:\(source.home.address?.absoluteString ?? ""):\(source.home.userID ?? ""):\(summary.id):\(summary.updatedAt?.timeIntervalSince1970.description ?? "unversioned")"
    }
}

@MainActor
final class MixArtworkCache {
    static let shared = MixArtworkCache()
    private var values: [MixArtworkRequest: [URL]] = [:]
    private var pending: [MixArtworkRequest: Task<[URL], Never>] = [:]
    /// What each mix was last drawn with. Apart from `values`, which stand in for a mix's own cover that didn't load.
    private var drawn: [MixArtworkRequest: [URL]] = [:]

    func known(for request: MixArtworkRequest) -> [URL]? { drawn[request] }

    func keep(_ covers: [URL], for request: MixArtworkRequest) {
        // None is the answer of a server that couldn't be reached, too: the next card asks again.
        drawn[request] = covers.isEmpty ? nil : covers
    }

    func covers(
        for request: MixArtworkRequest, connection: JellyfinConnection, capabilities: AllstarrCapabilities?
    ) async -> [URL] {
        if case .cover(let url) = request.summary.artworkSource() {
            do {
                _ = try await ArtworkPipeline.shared.decodedImage(for: url, pixelSize: 600)
                try Task.checkCancellation()
                return [url]
            } catch {
                guard !Task.isCancelled else { return [] }
            }
        }
        if case .mosaic(let covers) = request.summary.artworkSource(coverFailed: true) { return covers }
        guard request.summary.state == .ready, !Task.isCancelled else { return [] }
        if let covers = values[request] { return covers }
        if let task = pending[request] { return await task.value }
        // Shared requests finish even when one of their cards scrolls off screen.
        let task = Task {
            defer { pending[request] = nil }
            if let accountID = request.source.home.accountID, request.summary.updatedAt != nil,
                let covers = await ResponseCache.shared.load([URL].self, accountID: accountID, key: request.responseKey)
            {
                values[request] = covers
                return covers
            }
            do {
                let tracks = try await AllstarrService(connection: connection, capabilities: capabilities)
                    .mixItems(mixId: request.summary.id)
                var seen: Set<URL> = []
                let covers = Array(tracks.compactMap(\.artworkURL).filter { seen.insert($0).inserted }.prefix(4))
                values[request] = covers
                if let accountID = request.source.home.accountID, request.summary.updatedAt != nil {
                    try? await ResponseCache.shared.save(covers, accountID: accountID, key: request.responseKey)
                }
                return covers
            } catch {
                return []
            }
        }
        pending[request] = task
        return await task.value
    }

    static func knownPalette(for covers: [URL]) -> ArtworkPalette? {
        for url in MixPresentation.mosaicCovers(covers) {
            if let palette = ArtworkPalette.cached(for: url) { return palette }
        }
        return nil
    }

    static func palette(for covers: [URL]) async -> ArtworkPalette? {
        for url in MixPresentation.mosaicCovers(covers) {
            if let palette = await ArtworkPalette.load(from: url) { return palette }
            guard !Task.isCancelled else { return nil }
        }
        return nil
    }
}

#Preview("Mix artwork placeholder") {
    MixArtwork(
        summary: AllstarrMix(
            id: "heavy-rotation", kind: "on-repeat", name: "Heavy Rotation",
            description: "Your most played, last 30 days", state: .ready,
            itemCount: 50, duration: 11_520, updatedAt: nil, coverURL: nil, inApps: true, playlistId: nil
        )
    )
    .frame(width: 140, height: 140)
    .clipShape(.rect(cornerRadius: SongbirdRadius.cover))
}
