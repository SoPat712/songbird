import SwiftUI

/// Holds an animation without an end, and takes it out of the page while nobody can see it.
///
/// A lazy stack or grid keeps rows that have left the screen, and an endless animation in one of them goes on there:
/// the whole page is drawn again for every frame. Three covers of Home, pushed below the screen before they had
/// loaded, kept a processor core a quarter busy for as long as the app was open, under the player too.
public struct OnScreenOnly<Content: View>: View {
    @ViewBuilder private let content: () -> Content
    // Starts out true, so that what appears is built once, not empty first.
    @State private var isOnScreen = true

    /// Shows `content` for as long as this view is on screen.
    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    /// The content, or nothing in the same place.
    public var body: some View {
        ZStack {
            Color.clear
            if isOnScreen { content() }
        }
        .onAppear { isOnScreen = true }
        .onDisappear { isOnScreen = false }
    }
}
