#if DEBUG
import SwiftUI
import UIKit

/// Requests the screenshot tour's orientation when the launch window joins its scene.
struct LaunchOrientationRequest: UIViewRepresentable {
    func makeUIView(context: Context) -> LaunchOrientationView { LaunchOrientationView() }

    func updateUIView(_ uiView: LaunchOrientationView, context: Context) {}
}

final class LaunchOrientationView: UIView {
    private var requestedSceneID: String?

    override func didMoveToWindow() {
        super.didMoveToWindow()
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
}
#endif
