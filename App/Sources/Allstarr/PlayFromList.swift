import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The playing song's places, in a list that grows out of the logo in the player. A sheet over the player was a lot for
/// one tap on one name.
struct PlayFromList: View {
    let track: PlayableTrack
    let openDetails: @MainActor () -> Void
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.dismiss) private var dismiss
    private let picker = SourcePicker.shared

    private var context: SourcePicker.Context {
        SourcePicker.Context(accounts: accounts, player: player, factsStore: factsStore)
    }

    private static let automatic = String(localized: "Automatic", comment: "The server picks a song's source.")
    private static let details = String(localized: "Song Details")

    var body: some View {
        let offer = picker.offers[track.id]
        let choices = offer?.choices
        let places = choices?.places ?? []
        let ticked = picker.ticked(for: track.id, in: context)
        let names = [Self.automatic] + places.map { choices?.name(of: $0) ?? $0.provider.name } + [Self.details]
        // One row stands in for the places until the server has named them.
        let rows = places.isEmpty ? 2 : places.count + 2
        MarkedChoiceList(names: names, usualHeight: CGFloat(rows) * MarkedChoice.rowHeight + 13) {
            if let choices, !places.isEmpty {
                MarkedChoiceRow(name: Self.automatic, isChosen: ticked == .automatic) {
                    choose(.automatic)
                } mark: {
                    MarkedChoice.symbol("wand.and.sparkles")
                }
                ForEach(places) { place in
                    MarkedChoiceRow(name: choices.name(of: place), isChosen: ticked == .candidate(place.id)) {
                        choose(.candidate(place.id))
                    } mark: {
                        SongProviderIcon(provider: place.provider, size: MarkedChoice.markSize)
                    }
                }
            } else {
                waiting(offer)
            }
            Divider()
                .padding(.horizontal, MarkedChoice.margin)
                .padding(.vertical, 6)
            MarkedChoiceRow(name: Self.details) {
                dismiss()
                openDetails()
            } mark: {
                MarkedChoice.symbol("info.circle")
            }
        }
        .task(id: track.id) { picker.load(track.id, in: context) }
        .onChange(of: picker.serviceHeard(of: track.id, in: context)) { _, service in
            picker.hear(service, for: track.id, in: context)
        }
    }

    @ViewBuilder
    private func waiting(_ offer: PlayFromOffer?) -> some View {
        if offer?.hasFailed == true {
            MarkedChoiceRow(name: String(localized: "Try Again")) {
                picker.load(track.id, isRetry: true, in: context)
            } mark: {
                MarkedChoice.symbol("arrow.clockwise")
            }
        } else if offer?.isLoading ?? true {
            LoadingDots(color: .primary)
                .frame(maxWidth: .infinity, minHeight: MarkedChoice.rowHeight)
                .accessibilityLabel("Loading song versions")
        } else {
            Text("No other sources")
                .foregroundStyle(.primary.opacity(0.85))
                .frame(maxWidth: .infinity, minHeight: MarkedChoice.rowHeight)
        }
    }

    private func choose(_ choice: PlayFromChoice) {
        dismiss()
        picker.choose(choice, for: track, startsSong: false, in: context)
    }
}

/// "Play From" in a song's menu: the same places, one level down. Picking one starts the song from there.
struct PlayFromMenu: View {
    let track: PlayableTrack
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    private let picker = SourcePicker.shared

    private var context: SourcePicker.Context {
        SourcePicker.Context(accounts: accounts, player: player, factsStore: factsStore)
    }

    var body: some View {
        Menu {
            rows
                .onAppear { picker.load(track.id, in: context) }
                .onChange(of: picker.serviceHeard(of: track.id, in: context)) { _, service in
                    picker.hear(service, for: track.id, in: context)
                }
        } label: {
            Label(
                String(localized: "Play From", comment: "Song menu: choose which service the song plays from."),
                systemImage: "arrow.triangle.branch")
        }
    }

    @ViewBuilder
    private var rows: some View {
        let offer = picker.offers[track.id]
        if let choices = offer?.choices, !choices.places.isEmpty {
            let ticked = picker.ticked(for: track.id, in: context)
            row(
                String(localized: "Automatic", comment: "The server picks a song's source."), .automatic,
                mark: Image(systemName: "wand.and.sparkles"), isTicked: ticked == .automatic)
            ForEach(choices.places) { place in
                row(
                    choices.name(of: place), .candidate(place.id),
                    mark: picker.menuMarks.mark(of: place.provider), isTicked: ticked == .candidate(place.id))
            }
        } else if offer?.hasFailed == true {
            Text("Couldn't load versions")
        } else if offer?.isLoading ?? true {
            Text("Looking for sources…")
        } else {
            Text("No other sources")
        }
    }

    private func row(_ name: String, _ choice: PlayFromChoice, mark: Image, isTicked: Bool) -> some View {
        Button {
            picker.choose(choice, for: track, startsSong: true, in: context)
        } label: {
            Label {
                // A menu's own checkmark takes the place of the logos.
                Text(verbatim: isTicked ? "\(name)  ✓" : name)
            } icon: {
                mark
            }
        }
    }
}
