import DesignSystem
import SwiftUI

/// "Try Again", the one retry button of a failed load: the accent, a 44-point target.
struct TryAgainButton: View {
    /// What VoiceOver says, such as "Try loading albums again".
    let spokenLabel: String
    let retry: @MainActor () async -> Void

    var body: some View {
        Button {
            Task { await retry() }
        } label: {
            Text("Try Again")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .tint(SongbirdColor.accent)
        .accessibilityLabel(spokenLabel)
    }
}

/// A whole page that couldn't load: the mark, what failed, what to do, and Try Again.
/// For a list page with nothing of its own to show (Songs, Albums, Artists, Favorites, Playlists, a genre, a
/// decade, Search). A page whose top did load uses `InlineLoadError` under it.
struct PageLoadError: View {
    /// "Couldn't load albums".
    let title: String
    let spokenRetryLabel: String
    let retry: @MainActor () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text("Check your connection and try again.")
        } actions: {
            TryAgainButton(spokenLabel: spokenRetryLabel, retry: retry)
        }
    }
}

/// A part of a page that couldn't load while the rest stands: a quiet line and Try Again under it.
/// For the songs under an album's, playlist's or artist's header, and for the next page of a long list.
struct InlineLoadError: View {
    /// "Couldn't load album", or the server's own sentence.
    let message: String
    let spokenRetryLabel: String
    let retry: @MainActor () async -> Void

    var body: some View {
        VStack(spacing: 4) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            TryAgainButton(spokenLabel: spokenRetryLabel, retry: retry)
        }
    }
}
