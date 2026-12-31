import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// What the page of a song without lyrics can do about them with LRCLIB.
enum LrclibOffer: Equatable {
    /// LRCLIB is off and this is the first song without lyrics: the page asks, once.
    case switchOn
    /// The listener took LRCLIB's lyrics off this song. The lyrics button's menu, where they did that, is out of reach
    /// without lyrics.
    case bringBack

    /// Nil where there is nothing to offer: with allstarr, offline, once the listener has answered, or for a song LRCLIB
    /// can't be asked about.
    @MainActor
    init?(track: PlayableTrack?, accounts: AccountManager, isOffline: Bool, lrclib: LrclibLyrics = .shared) {
        guard !isOffline, let track, let accountID = accounts.currentAccountId, accounts.canUseLrclib,
            LrclibSong(track, accountID: accountID) != nil
        else { return nil }
        if lrclib.isOn, lrclib.isSetAside(itemID: track.id, accountID: accountID) {
            self = .bringBack
        } else if !lrclib.isOn, !lrclib.offerIsAnswered {
            self = .switchOn
        } else {
            return nil
        }
    }
}

/// Asks whether to look for missing lyrics on LRCLIB, and says what it is sent. About as high as the next song's card,
/// whose place it takes until it is answered.
struct LrclibOfferView: View {
    let color: Color
    let onAnswer: @MainActor (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // The room under the cover of a small phone is a little too low for buttons of the usual size.
        ViewThatFits(in: .vertical) {
            question(.regular)
            question(.small)
        }
    }

    private func question(_ size: ControlSize) -> some View {
        VStack(spacing: 10) {
            Text(
                "Look for lyrics on lrclib.net? It gets the title, artist, album and length of songs without timed lyrics."
            )
            .font(.footnote)
            .foregroundStyle(color.dimmed(0.6))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Button("No Thanks") { onAnswer(false) }
                Button("Look on LRCLIB") { onAnswer(true) }
                    .fontWeight(.semibold)
            }
            .buttonStyle(.glass)
            .controlSize(size)
            .foregroundStyle(color)
        }
    }
}
