import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// What the sheets that compare two artists or two albums share: their answers, and how each one went.
enum MatchChange: Equatable {
    case same, notSame, undo
}

/// How one answer went.
enum MatchAnswerResult: Equatable {
    case saved, householdFix, failed

    /// What the sheet tells the listener after a round of answers, or nil when every one was saved.
    static func message(for results: some Collection<MatchAnswerResult>) -> String? {
        if results.contains(.failed) {
            return String(localized: "Some answers weren't saved. Check your connection and try again.")
        }
        if results.contains(.householdFix) {
            return String(localized: "Your server's admin set one of these. Ask them to change it.")
        }
        return nil
    }

    /// Sends one answer per id, side by side, and returns how each went.
    static func collect(
        _ ids: [String], _ send: @escaping @Sendable (String) async throws -> Void
    ) async -> [String: MatchAnswerResult] {
        await withTaskGroup(of: (String, MatchAnswerResult).self) { group in
            for id in ids {
                group.addTask {
                    do {
                        try await send(id)
                        return (id, .saved)
                    } catch AllstarrLinkError.householdFix {
                        return (id, .householdFix)
                    } catch {
                        return (id, .failed)
                    }
                }
            }
            var results: [String: MatchAnswerResult] = [:]
            for await (id, result) in group { results[id] = result }
            return results
        }
    }
}

extension View {
    /// The small accent capsule that acts at once: Review, Undo.
    func matchPill() -> some View {
        font(.subheadline.weight(.semibold))
            .foregroundStyle(SongbirdColor.accent)
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(SongbirdColor.accent.opacity(0.14), in: .capsule)
    }

    /// One group of rows on the sheet.
    func matchCard() -> some View {
        background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: SongbirdRadius.cardLarge))
    }
}

/// One line on an artist's or an album's page: the others' pictures, where they are, and Review.
struct MatchLine: View {
    let artworkURLs: [URL?]
    let placeholder: ArtworkPlaceholder
    let title: String
    let places: String
    let hint: String
    let review: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isRound = placeholder == .person
        // Beside the pictures and the button, large words broke into a column.
        let isLarge = dynamicTypeSize.isAccessibilitySize
        let layout =
            isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        Button(action: review) {
            layout {
                HStack(spacing: -10) {
                    ForEach(Array(artworkURLs.prefix(3).enumerated()), id: \.offset) { index, url in
                        ArtworkImage(url: url, cornerRadius: isRound ? 15 : 5, placeholder: placeholder)
                            .frame(width: 30, height: 30)
                            .padding(2)
                            .background(
                                Color(.secondarySystemBackground), in: .rect(cornerRadius: isRound ? 17 : 7)
                            )
                            .zIndex(Double(3 - index))
                    }
                }
                .padding(.leading, -2)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(places)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(isLarge ? 3 : 1)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("Review").matchPill()
            }
            .padding(.vertical, 12)
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.card))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(places)")
        .accessibilityHint(hint)
        .accessibilityAddTraits(.isButton)
    }
}

/// The small words over a group of rows.
struct MatchCaption: View {
    let text: Text

    var body: some View {
        text
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 30)
            .padding(.top, 16)
            .padding(.bottom, 7)
    }
}

/// Something already settled, with the one button that changes it.
struct MatchSettledRow: View {
    let artworkURL: URL?
    let placeholder: ArtworkPlaceholder
    let provider: AllstarrProvider?
    let place: String
    let details: String
    let change: String
    let isDisabled: Bool
    let action: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Beside the button, large words broke in the middle.
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        HStack(spacing: 12) {
            ArtworkImage(
                url: artworkURL, cornerRadius: placeholder == .person ? 20 : SongbirdRadius.coverRow,
                placeholder: placeholder
            )
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if let provider { SongProviderIcon(provider: provider, size: 16) }
                        Text(place)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    Text(details)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                Button(action: action) {
                    Text(change)
                        .matchPill()
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .accessibilityLabel("\(change), \(place)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// The two answers, kept at the bottom of the sheet, for the picked rows.
struct MatchAnswerButtons: View {
    let same: String
    let isDisabled: Bool
    /// True for the same one, false for another.
    let send: @MainActor (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPadDevice) private var isPadDevice

    var body: some View {
        // Side by side, large words broke in the middle; one above the other they'd cover the rows at full size.
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Button {
                send(false)
            } label: {
                Text("Not the Same")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            Button {
                send(true)
            } label: {
                Text(same)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(SongbirdColor.accent)
        }
        .controlSize(.large)
        .font(.body.weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .disabled(isDisabled)
        .padding(.horizontal, 16)
        .padding(.top, Self.fade)
        // An iPad's sheet has no home bar under it: 6 points left the buttons at its very edge.
        .padding(.bottom, isPadDevice ? 16 : 6)
        // The sheet's own color: the buttons are glass, and a row's words showed through "Not the Same".
        .background {
            let ground = Color(.systemGroupedBackground)
            VStack(spacing: 0) {
                LinearGradient(colors: [ground.opacity(0), ground], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.fade)
                ground
            }
            .ignoresSafeArea(edges: .bottom)
        }
    }

    /// The height over which the rows fade out above the buttons.
    private static let fade: CGFloat = 24
}

/// A hint's icon beside its first line, the text wrapping under itself.
struct MatchHintStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}
