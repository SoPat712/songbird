import SwiftUI

/// How a sheet is closed (since 2026-11-30).
///
/// A sheet the listener only reads or picks from has one ✕ at its top right: this glass button where the sheet
/// draws its own top, or `sheetCloseBar` where it has a navigation bar. A sheet where something is typed or
/// changed and then sent keeps Cancel at the left and its named action at the right (Report a problem, Add
/// address, ListenBrainz). A sheet that asks a question keeps its answers at the bottom and has no ✕.
struct SheetCloseButton: View {
    var spokenLabel = String(localized: "Close")
    let close: @MainActor () -> Void

    var body: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(.circle)
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(spokenLabel)
    }
}

extension View {
    /// The ✕ of a sheet with a navigation bar: the system's own close button, at the top right.
    func sheetCloseBar(spokenLabel: String = String(localized: "Close"), close: @escaping @MainActor () -> Void) -> some View {
        toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .close, action: close)
                    // The ✕ is the color of the sheet's words, not the accent a sheet's controls take.
                    .tint(.primary)
                    .accessibilityLabel(spokenLabel)
            }
        }
    }
}
