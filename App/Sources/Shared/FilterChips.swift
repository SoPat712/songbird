import DesignSystem
import SwiftUI

/// A row of choices above what they change: Search's All, Songs, Lyrics, Albums
/// and Artists; New releases' kinds; the periods, years and layers of the Listening pages. One of them is always
/// chosen. The row scrolls sideways when the choices don't fit, and takes the side margin of the page it is on.
struct FilterChips<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    /// The page's margin on a phone.
    var margin: CGFloat = 16
    var unselectedFill = Color(.secondarySystemBackground)
    /// False where a choice replaces the whole list under the chips at once.
    var animates = true
    let title: (Value) -> String
    @Environment(\.widePage) private var widePage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { row in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(options, id: \.self) { option in
                        FilterChip(
                            title: title(option), isSelected: option == selection, unselectedFill: unselectedFill
                        ) {
                            withAnimation(animates && !reduceMotion ? SongbirdMotion.small : nil) { selection = option }
                        }
                    }
                }
                .padding(.horizontal, widePage?.margin ?? margin)
            }
            .scrollIndicators(.hidden)
            // Chosen where the row's end cuts it off, or by something else than a tap, it comes into full view.
            .onChange(of: selection, initial: true) { old, new in
                withAnimation(old == new || reduceMotion ? nil : SongbirdMotion.small) {
                    row.scrollTo(new, anchor: .center)
                }
            }
        }
    }
}

/// One capsule of such a row, 36 points high inside a 44-point target; chosen, it is in the accent and bold.
struct FilterChip: View {
    let title: String
    let isSelected: Bool
    var unselectedFill = Color(.secondarySystemBackground)
    let choose: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var fontSize: CGFloat = 14

    var body: some View {
        Button(action: choose) {
            Text(title)
                .font(.system(size: fontSize, weight: isSelected ? .bold : .semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .foregroundStyle(isSelected ? SongbirdColor.onAccent : Color.primary)
                .background(isSelected ? SongbirdColor.accent : unselectedFill, in: .capsule)
                .frame(minHeight: 44)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        // The 44-point target overlaps the rows above and below instead of pushing them away.
        // Large text fills that height, and the row would cut its edges off.
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 0 : -4)
    }
}
