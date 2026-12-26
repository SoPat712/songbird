import DesignSystem
import SwiftUI

extension EnvironmentValues {
    /// The buttons the wide window's player bar has room for.
    @Entry var playerBarPieces = PlayerBarPieces.all
}

/// Stands the player's bar in the middle of the page at the window's foot: beside the sidebar while that is open, and in
/// the middle of the window while the tabs are at the top. It is laid out by what the sidebar covers of the window
/// (`PageRoom`), and adds no animation to it, so that the bar and the page move as one.
///
/// In a window taller than wide the sidebar lies over the page and dims it. The bar moves aside there too, but stays
/// bright: it is over both, and its buttons go on working.
struct PlayerBarPlace: ViewModifier {
    /// The last window measured, which the next bar starts from: its first frame then has the right buttons.
    @MainActor private static var lastWindowWidth: CGFloat?
    /// From the bar to the window's lower edge. The tabs reach down to it past the safe area, so this clears the
    /// home indicator too.
    private static let bottom: CGFloat = 20

    @Environment(PageRoom.self) private var room: PageRoom?
    @ScaledMetric(relativeTo: .subheadline) private var titleScale: CGFloat = 1
    @State private var windowWidth = Self.lastWindowWidth

    func body(content: Content) -> some View {
        let sidebar = room?.coveredWidth ?? 0
        content
            .environment(\.playerBarPieces, pieces(beside: sidebar))
            .frame(maxWidth: PlayerBarPieces.widest)
            #if DEBUG
        .overlay(alignment: .top) { if DebugSidebarSwitch.isRequested { DebugPageEdge(isBar: true) } }
            #endif
            .padding(.horizontal, PlayerBarPieces.margin)
            .frame(maxWidth: .infinity)
            .padding(.leading, sidebar)
            .padding(.bottom, Self.bottom)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: { width in
                guard width > 0, width != windowWidth else { return }
                Self.lastWindowWidth = width
                // Only the buttons that come or go are eased by this; the bar's own width follows the window.
                withAnimation(windowWidth == nil ? nil : SongbirdMotion.quick) { windowWidth = width }
            }
    }

    private func pieces(beside sidebar: CGFloat) -> PlayerBarPieces {
        guard let windowWidth else { return .all }
        return PlayerBarPieces(
            room: windowWidth - sidebar, narrowestTitle: PlayerBarPieces.narrowestTitle(textScale: titleScale))
    }
}
