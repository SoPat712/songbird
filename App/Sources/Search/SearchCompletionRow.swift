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
                        .frame(minHeight: SearchRowUnderTabs.height)
                        .background(Color(.tertiarySystemFill), in: .capsule)
                        .frame(minHeight: SearchRowUnderTabs.reach)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Search for \(completion)"))
                }
            }
            .padding(.horizontal, pageMargin)
        }
        .scrollIndicators(.hidden)
        .modifier(SearchRowUnderTabs())
    }
}

/// The room of the row under the result tabs, which has either ways to finish the search's words or the filter in it:
/// the results under it stay where they are when one takes the other's place.
struct SearchRowUnderTabs: ViewModifier {
    /// Of the shapes that are seen in it, and of the finger's reach around them.
    static let height: CGFloat = 34
    static let reach: CGFloat = 44

    func body(content: Content) -> some View {
        // The row keeps the shapes' spacing, not their reach's.
        content.padding(.top, -5).padding(.bottom, 3)
    }
}
