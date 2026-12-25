import SwiftUI

/// The suggestions as a row of chips under the filters. A list over the results (the system's search suggestions)
/// would have hidden the results that already update as each letter is typed.
struct SearchCompletionRow: View {
    let completions: [String]
    let complete: @MainActor (String) -> Void
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(completions, id: \.self) { completion in
                    Button {
                        complete(completion)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(completion)
                                .font(.subheadline)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 34)
                        .background(Color(.tertiarySystemFill), in: .capsule)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Search for \(completion)"))
                }
            }
            .padding(.horizontal, pageMargin)
        }
        .scrollIndicators(.hidden)
        // The chips' touch area is taller than their shape; the row keeps the shape's spacing.
        .padding(.top, -5)
        .padding(.bottom, 3)
    }
}
