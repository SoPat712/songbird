#if DEBUG
import Player
import SwiftUI

/// Hosts the long lyrics fixture with local mix state and no playback engine.
struct DebugKaraokeUIScreen<Content: View>: View {
    @ViewBuilder let content: () -> Content
    // `-SongbirdDebugKaraokeUISix`: six sliders, as with the guitar and piano model.
    @State private var controls = KaraokeControlsState(
        modelAvailable: true,
        sourceCount: ProcessInfo.processInfo.arguments.contains("-SongbirdDebugKaraokeUISix") ? 6 : 4
    )
    @State private var didRunDemo = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content()
            .environment(PlayerController?.none)
            .environment(\.lyricsKaraokeControls, controls)
            .task {
                // `-SongbirdDebugKaraokeUIOpen` / `-SongbirdDebugKaraokeUIExpanded`: the sliders stay open for screenshots.
                let arguments = ProcessInfo.processInfo.arguments
                if arguments.contains("-SongbirdDebugKaraokeUINeedsSong") {
                    controls.debugHoldNeedsConnectionNote()
                    return
                }
                if arguments.contains("-SongbirdDebugKaraokeUIOpen")
                    || arguments.contains("-SongbirdDebugKaraokeUIExpanded")
                {
                    if arguments.contains("-SongbirdDebugKaraokeUIExpanded") {
                        controls.showAllStems()
                    } else {
                        controls.tapMicrophone()
                    }
                    controls.setLevel(0.3, for: .vocals)
                    controls.setLevel(0.55, for: .drums)
                    // A held touch keeps the panel from hiding after four idle seconds.
                    controls.beginTouch()
                    return
                }
                guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugKaraokeUIDemo"), !didRunDemo else {
                    return
                }
                didRunDemo = true
                do {
                    // The screen finishes appearing first, so a recording shows the panel grow.
                    try await Task.sleep(for: .seconds(1.5))
                    DebugHitchProbe.mark("karaoke open")
                    controls.tapMicrophone()
                    try await Task.sleep(for: .milliseconds(600))
                    DebugHitchProbe.mark("karaoke level")
                    controls.beginTouch()
                    withAnimation(reduceMotion ? nil : .linear(duration: 0.75)) {
                        controls.setLevel(0.75, for: .vocals)
                    }
                    try await Task.sleep(for: .milliseconds(750))
                    controls.endTouch()
                    try await Task.sleep(for: .milliseconds(600))
                    DebugHitchProbe.mark("karaoke drums")
                    controls.beginTouch()
                    withAnimation(reduceMotion ? nil : .linear(duration: 0.75)) {
                        controls.setLevel(0.55, for: .drums)
                    }
                    try await Task.sleep(for: .seconds(1))
                    DebugHitchProbe.mark("karaoke close")
                    controls.hideSliders()
                    try await Task.sleep(for: .milliseconds(600))
                    DebugHitchProbe.mark("karaoke reopen")
                    controls.showAllStems()
                    controls.beginTouch()
                    try await Task.sleep(for: .seconds(1))
                    controls.tapMicrophone()
                    DebugHitchProbe.mark("karaoke idle")
                } catch {
                    controls.endTouch()
                    controls.hideSliders()
                }
            }
    }
}
#endif
