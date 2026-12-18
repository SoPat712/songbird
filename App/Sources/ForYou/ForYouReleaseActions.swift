import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

enum ForYouReleaseIntent: Equatable {
    case open, play
}

struct ForYouReleaseInformation: Identifiable {
    let id = UUID()
    let release: AllstarrRelease
    let source: ForYouSourceID
    let intent: ForYouReleaseIntent
    let message: String
}

@MainActor
@Observable
final class ForYouReleaseActions {
    private(set) var resolvingID: String?
    var information: ForYouReleaseInformation?
    private var requestID: UUID?
    private var task: Task<AlbumDetail, Error>?

    func perform(
        _ release: AllstarrRelease, intent: ForYouReleaseIntent,
        source: ForYouSourceID, connection: JellyfinConnection?,
        router: BrowseRouter, player: PlayerController,
        isCurrentSource: @escaping @MainActor () -> Bool
    ) async {
        guard !Task.isCancelled, source.supportsReleases, isCurrentSource(), let connection, connection.isAllstarr
        else { return }
        if intent == .open {
            // The album page loads its own songs and shows its own errors, so it opens at once.
            cancel()
            router.show(release.album)
            return
        }
        task?.cancel()
        let request = UUID()
        requestID = request
        resolvingID = release.id
        information = nil
        let playbackRequest = intent == .play ? player.beginPlaybackRequest() : nil
        let task = Task {
            let detail = try await connection.musicLibrary.album(id: release.albumId)
            try Task.checkCancellation()
            return detail
        }
        self.task = task
        defer {
            if requestID == request {
                requestID = nil
                resolvingID = nil
                self.task = nil
            }
        }
        do {
            let album = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled, isCurrentSource(), requestID == request else { return }
            switch intent {
            case .open:
                router.show(album.summary)
            case .play:
                guard !album.tracks.isEmpty else {
                    information = ForYouReleaseInformation(
                        release: release, source: source, intent: intent,
                        message: String(localized: "This release doesn't have playable songs in your library yet.")
                    )
                    return
                }
                player.play(
                    album.tracks.map(\.track),
                    context: QueueContext(kind: .album, id: album.id, title: album.summary.title),
                    requestToken: playbackRequest
                )
            }
        } catch {
            guard !Task.isCancelled, isCurrentSource(), requestID == request,
                !(error is CancellationError)
            else { return }
            information = ForYouReleaseInformation(
                release: release, source: source, intent: intent,
                message: String(
                    localized: "This release is from an artist you follow. We couldn't open it in your library.")
            )
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        requestID = nil
        resolvingID = nil
        information = nil
    }
}

struct ForYouReleaseInformationView: View {
    let information: ForYouReleaseInformation
    let retry: @MainActor () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ArtworkImage(
                        url: information.release.coverURL, cornerRadius: SongbirdRadius.coverHero, placeholder: .album
                    )
                    .frame(width: 220, height: 220)
                    VStack(spacing: 5) {
                        Text(MediaTitleFormatting.album(information.release.title))
                            .font(.title2.bold())
                        Text(MediaTitleFormatting.artist(information.release.artist.name))
                            .font(.body)
                            .foregroundStyle(.secondary)
                        Text(
                            [
                                ForYouFormatting.kind(information.release),
                                ForYouFormatting.date(information.release, locale: locale, timeZone: timeZone),
                            ].compactMap { $0 }.joined(separator: " · ")
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    Text(information.message)
                        .font(.body)
                        .foregroundStyle(.secondary)
                    Button(action: retry) {
                        Text("Try Again")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(
                        "Check your library for \(MediaTitleFormatting.album(information.release.title)) again")
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            .phoneLandscapeReadingWidth()
            .navigationTitle("Release")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                        .tint(.primary)
                        .accessibilityLabel("Close release information")
                }
            }
        }
        .tint(SongbirdColor.accent)
        .presentationDragIndicator(.visible)
    }
}

struct ForYouReleasePresentation: ViewModifier {
    @Bindable var actions: ForYouReleaseActions
    let source: ForYouSourceID
    let connection: JellyfinConnection?
    let isCurrentSource: @MainActor () -> Bool
    @Environment(BrowseRouter.self) private var router
    @Environment(PlayerController.self) private var player

    func body(content: Content) -> some View {
        content
            .sheet(item: $actions.information) { information in
                if information.source == source, isCurrentSource() {
                    ForYouReleaseInformationView(information: information) {
                        Task {
                            await actions.perform(
                                information.release, intent: information.intent,
                                source: source, connection: connection, router: router, player: player,
                                isCurrentSource: isCurrentSource
                            )
                        }
                    }
                } else {
                    ContentUnavailableView("Account changed", systemImage: "person.crop.circle")
                }
            }
            .onChange(of: source) { actions.cancel() }
            .onDisappear { actions.cancel() }
    }
}
