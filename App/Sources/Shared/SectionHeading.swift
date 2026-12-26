import DesignSystem
import SwiftUI

/// A section's name on a scrolling page, drawn in one place.
///
/// Two sizes: `.page` (title 2, bold) for the sections of a tab's own page (Home, For You, Library, Playlists) and
/// `.detail` (title 3, bold) for the sections inside a page about one thing (an artist, an album's shelves) and
/// for Search. A name that opens a page of everything in its section is a button with an arrow after it;
/// a name alone is only a header. The view adds no side margin: its page does.
struct SectionHeading: View {
    enum Size {
        case page, detail

        var font: Font {
            switch self {
            case .page: .title2.bold()
            case .detail: .title3.bold()
            }
        }
    }

    let title: String
    /// A quiet second line under the name, such as "From 12 artists you follow".
    var detail: Text?
    var size = Size.page
    /// Opens the section's whole list; nil leaves the name a plain header.
    var opens: (@MainActor () -> Void)?
    /// A grid that already shows everything keeps the button without the arrow.
    var showsArrow = true

    var body: some View {
        if let opens {
            Button(action: opens) {
                SectionHeadingLinkLabel(title: title, detail: detail, size: size, showsArrow: showsArrow)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), see all")
        } else if detail != nil {
            VStack(alignment: .leading, spacing: 0) {
                name
                detailLine
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            name
        }
    }

    private var name: some View {
        Text(title)
            .font(size.font)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var detailLine: some View {
        if let detail {
            detail
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// A section's name with its arrow, as the label of whatever opens the section's page: `SectionHeading` makes a
/// button of it, and a page that opens by value wraps it in a `NavigationLink`.
struct SectionHeadingLinkLabel: View {
    let title: String
    var detail: Text?
    var size = SectionHeading.Size.page
    var showsArrow = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Text(title)
                    .font(size.font)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if showsArrow { SectionHeadingArrow() }
            }
            if let detail {
                detail
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(.rect)
        // The 44-point touch height must not push the rows under the name away: a name alone is about 28 tall.
        .padding(.vertical, detail == nil ? -8 : -4)
    }
}

/// The arrow after a section's name that opens a page.
struct SectionHeadingArrow: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.body.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }
}

/// The quiet text button at the end of a section's heading row: "See all", "See all 24", "Clear".
/// Kept for a list that grows where it stands and for Search's sections.
struct SectionHeadingAction: View {
    let title: String
    var spokenTitle: String?
    /// Where the word stands in its 44 points. A short one at the page's margin ends there.
    var alignment = Alignment.center
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) { SectionHeadingActionLabel(title: title, alignment: alignment) }
            .buttonStyle(.plain)
            .accessibilityLabel(spokenTitle ?? title)
    }
}

/// The words of `SectionHeadingAction`, for a link that isn't a button of its own (a `NavigationLink`).
/// A 44-point target that doesn't make the heading's row taller than its name.
struct SectionHeadingActionLabel: View {
    let title: String
    var alignment = Alignment.center

    var body: some View {
        Text(title)
            .font(.subheadline)
            .foregroundStyle(SongbirdColor.accent)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: 44, minHeight: 44, alignment: alignment)
            .contentShape(.rect)
            .padding(.vertical, -8)
    }
}
