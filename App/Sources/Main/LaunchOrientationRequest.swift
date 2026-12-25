#if DEBUG
import SwiftUI
import UIKit

/// Requests the screenshot tour's orientation when the launch window joins its scene, and the size of a smaller phone
/// for looking at its layout without another simulator (`-SongbirdDebugWindow 375x667`). `-SongbirdDebugLook dark`
/// draws the app dark, or light, whatever the device is set to.
struct LaunchOrientationRequest: UIViewRepresentable {
    func makeUIView(context: Context) -> LaunchOrientationView { LaunchOrientationView() }

    func updateUIView(_ uiView: LaunchOrientationView, context: Context) {}
}

final class LaunchOrientationView: UIView {
    private var requestedSceneID: String?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        shrinkWindow()
        switch UserDefaults.standard.string(forKey: "SongbirdDebugLook") {
        case "dark": window?.overrideUserInterfaceStyle = .dark
        case "light": window?.overrideUserInterfaceStyle = .light
        default: break
        }
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-SongbirdForceOrientation"),
            arguments.indices.contains(index + 1), ["landscape", "turning", "once"].contains(arguments[index + 1]),
            let scene = window?.windowScene,
            requestedSceneID != scene.session.persistentIdentifier
        else { return }
        requestedSceneID = scene.session.persistentIdentifier
        window?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        guard arguments[index + 1] != "landscape" else {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
            return
        }
        // Once, to close a screen the other way round than it was opened.
        guard arguments[index + 1] != "once" else {
            Task { [weak scene] in
                try? await Task.sleep(for: .seconds(9))
                // After a slow launch the page that may lie sideways isn't open yet, and the request is refused.
                for _ in 0..<20 {
                    guard let scene, scene.effectiveGeometry.interfaceOrientation.isPortrait else { return }
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            return
        }
        // Back and forth, to film a screen while the phone is turned.
        Task { [weak scene] in
            var isSideways = false
            while let scene, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                isSideways.toggle()
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: isSideways ? .landscapeRight : .portrait))
            }
        }
    }

    /// The whole window, so sheets, menus and the player get the small phone's room too. It lies 20 points into the
    /// top safe area, which leaves it the height of a status bar as on a phone with a Home button, and ends above
    /// the bottom one.
    private func shrinkWindow() {
        let sides = (UserDefaults.standard.string(forKey: "SongbirdDebugWindow") ?? "").split(separator: "x")
            .compactMap { Double($0) }
        guard sides.count == 2, let window, let scene = window.windowScene else { return }
        let size = CGSize(width: sides[0], height: sides[1])
        Task { [weak window] in
            // The scene gives the window its own size again while the app starts and after a turn.
            while let window, !Task.isCancelled {
                let screen = scene.effectiveGeometry.coordinateSpace.bounds
                let top = max(0, (scene.statusBarManager?.statusBarFrame.height ?? 62) - 20)
                let frame = CGRect(
                    x: ((screen.width - size.width) / 2).rounded(), y: min(top, max(0, screen.height - size.height)),
                    width: size.width, height: size.height)
                if window.frame != frame { window.frame = frame }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}
#endif
