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
            arguments.indices.contains(index + 1), arguments[index + 1] == "landscape",
            let scene = window?.windowScene,
            requestedSceneID != scene.session.persistentIdentifier
        else { return }
        requestedSceneID = scene.session.persistentIdentifier
        window?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
    }
}
#endif
