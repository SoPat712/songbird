import Observation
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// What the listener said about the song that plays. It outlives the menu that shows it, which is built anew each time
/// it opens.
@MainActor
@Observable
final class SongFeedback {
    static let shared = SongFeedback()

    private var trackId: String?
    private var said: AllstarrTrackFeedback?

    func kind(for trackId: String) -> AllstarrTrackFeedback.Kind? { self.trackId == trackId ? said?.kind : nil }

    func load(_ trackId: String, from service: AllstarrService) async {
        guard let answer = try? await service.feedback(on: trackId) else { return }
        self.trackId = trackId
        said = answer
    }

    /// Says `kind` about the song, or takes it back when that is what holds already.
    func toggle(_ kind: AllstarrTrackFeedback.Kind, on trackId: String, at service: AllstarrService) async {
        let isTakenBack = self.kind(for: trackId) == kind
        do {
            guard let answer = try await service.setFeedback(isTakenBack ? nil : kind, on: trackId) else {
                throw AllstarrServiceError.notFound
            }
            self.trackId = trackId
            said = answer
            Self.confirm(answer)
        } catch {
            QueueConfirmation.show(
                String(localized: "Your choice wasn't saved. Try again."), systemImage: "exclamationmark.triangle",
                seconds: 3)
        }
    }

    /// The menu is gone by now, and what was said shows only in what plays later.
    private static func confirm(_ feedback: AllstarrTrackFeedback) {
        switch feedback.kind {
        case .more:
            let words = feedback.about.map { String(localized: "You'll hear more \($0)") }
            QueueConfirmation.show(
                words ?? String(localized: "You'll hear more like this"), systemImage: "hand.thumbsup.fill", seconds: 2)
        case .less:
            QueueConfirmation.show(
                String(localized: "You'll hear this song less"), systemImage: "hand.thumbsdown.fill", seconds: 2)
        case nil:
            QueueConfirmation.show(String(localized: "Taken back"), systemImage: "arrow.uturn.backward")
        }
    }
}

/// "More Like This" and "Not for Me" side by side in the player's menu. The one that holds is filled, and a second tap
/// takes it back.
struct SongFeedbackButtons: View {
    let trackId: String
    let service: @MainActor () -> AllstarrService?
    private var feedback: SongFeedback { .shared }

    var body: some View {
        ControlGroup {
            button(.more, String(localized: "More Like This"), symbol: "hand.thumbsup")
                .onAppear {
                    guard let service = service() else { return }
                    Task { await feedback.load(trackId, from: service) }
                }
            button(.less, String(localized: "Not for Me"), symbol: "hand.thumbsdown")
        }
    }

    private func button(_ kind: AllstarrTrackFeedback.Kind, _ title: String, symbol: String) -> some View {
        let holds = feedback.kind(for: trackId) == kind
        return Button {
            guard let service = service() else { return }
            Task { await feedback.toggle(kind, on: trackId, at: service) }
        } label: {
            Label(title, systemImage: holds ? "\(symbol).fill" : symbol)
        }
        .accessibilityAddTraits(holds ? .isSelected : [])
    }
}
