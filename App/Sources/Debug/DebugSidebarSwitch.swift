#if DEBUG
import SwiftUI
import UIKit

/// `-SongbirdDebugSidebar <times>`: once a tour route's page is ready, presses the button that moves an iPad's tabs
/// between the sidebar and the bar at the top that many times, then twice in quick succession, each a step of its own
/// for the hitch probe (`-SongbirdDebugHitches`). For every frame it notes where the sidebar ends and where the page
/// beside it begins, and prints them once the step is over. With `-SongbirdDebugRecordFrames <per second>
/// -SongbirdDebugFramesByTime -SongbirdDebugFramesWhole` the whole run is saved as pictures too, which slows it down:
/// measure in a run without them.
@MainActor
final class DebugSidebarSwitch: NSObject {
    static let isRequested = times > 0
    private static let times = UserDefaults.standard.integer(forKey: "SongbirdDebugSidebar")
    private static var shared: DebugSidebarSwitch?

    private let tabs: UITabBarController
    private var link: CADisplayLink?
    private var pressed: CFTimeInterval = 0
    private var samples: [String] = []
    private var hasDescribed = false

    static func startIfRequested() {
        guard isRequested, shared == nil else { return }
        Task { @MainActor in
            // Lets the first rows' entrance finish.
            try? await Task.sleep(for: .seconds(2.5))
            guard let tabs = tabBarController() else {
                print("SIDEBAR no tab bar controller")
                return
            }
            let run = DebugSidebarSwitch(tabs: tabs)
            shared = run
            await run.run()
        }
    }

    private init(tabs: UITabBarController) {
        self.tabs = tabs
        super.init()
    }

    private func run() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        DebugHitchProbe.startIfRequested()
        let began = CACurrentMediaTime()
        DebugFrameRecorder.startIfRequested()
        describe()
        for time in 1...Self.times {
            await step("sidebar \(tabs.sidebar.isHidden ? "opens" : "closes") \(time)", presses: 1, began: began)
        }
        await step("sidebar twice", presses: 2, began: began)
        DebugHitchProbe.mark("sidebar done")
        print("SIDEBAR done")
    }

    private func step(_ name: String, presses: Int, began: CFTimeInterval) async {
        DebugHitchProbe.mark(name)
        samples = []
        pressed = CACurrentMediaTime()
        print("SIDEBAR \(name) at \(Int((pressed - began) * 1000)) ms of the recording")
        let link = CADisplayLink(target: self, selector: #selector(sample))
        link.add(to: .main, forMode: .common)
        self.link = link
        for press in 0..<presses {
            if press > 0 { try? await Task.sleep(for: .milliseconds(180)) }
            self.press()
        }
        try? await Task.sleep(for: .milliseconds(1_300))
        link.invalidate()
        self.link = nil
        samples.forEach { print($0) }
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func press() {
        let wasHidden = tabs.sidebar.isHidden
        if let button = switchButton() {
            button.sendActions(for: .primaryActionTriggered)
            if tabs.sidebar.isHidden == wasHidden { button.sendActions(for: .touchUpInside) }
            if tabs.sidebar.isHidden != wasHidden {
                samples.append("SIDEBAR pressed the system's button")
                return
            }
        }
        samples.append("SIDEBAR switched without the button")
        UIView.animate(springDuration: 0.5, bounce: 0) { tabs.sidebar.isHidden.toggle() }
    }

    @objc private func sample() {
        let after = Int((CACurrentMediaTime() - pressed) * 1000)
        let sidebar = sidebarView().map { Self.frameOnScreen($0) }
        let page = DebugPageEdge.views.allObjects.first { $0.window != nil && !$0.isHidden }.map(Self.frameOnScreen)
        samples.append(
            "EDGE +\(after) ms sidebar \(sidebar.map { String(format: "%.0f", $0.maxX) } ?? "-") page "
                + (page.map { String(format: "%.0f to %.0f, top %.0f", $0.minX, $0.maxX, $0.minY) } ?? "-"))
        if !hasDescribed, after > 40 {
            hasDescribed = true
            describeAnimations()
        }
    }

    private static func frameOnScreen(_ view: UIView) -> CGRect {
        let layer = view.layer.presentation() ?? view.layer
        guard let window = view.window else { return layer.frame }
        return layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer)
    }

    // MARK: - Finding the system's parts

    private static func tabBarController() -> UITabBarController? {
        func visit(_ controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            return controller.children.lazy.compactMap(visit).first
        }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .lazy.compactMap(\.rootViewController).compactMap(visit).first
    }

    private func views(under root: UIView, where matches: (UIView) -> Bool) -> [UIView] {
        root.subviews.flatMap { (matches($0) ? [$0] : []) + views(under: $0, where: matches) }
    }

    /// The tallest of the system's views named for the sidebar.
    private func sidebarView() -> UIView? {
        let height = tabs.view.bounds.height * 0.6
        return views(under: tabs.view) {
            String(describing: type(of: $0)).contains("Sidebar") && $0.bounds.height > height
                && (180...420).contains($0.bounds.width)
        }.first
    }

    private func symbols(in view: UIView) -> String {
        views(under: view) { $0 is UIImageView }.compactMap { ($0 as? UIImageView)?.image?.description }
            .joined(separator: " ")
    }

    private func switchButton() -> UIControl? {
        views(under: tabs.view.window ?? tabs.view) { view in
            guard view is UIControl, !view.isHidden, view.bounds.width < 80 else { return false }
            let words = [view.accessibilityIdentifier, view.accessibilityLabel, symbols(in: view)]
            return words.compactMap(\.self).joined(separator: " ").localizedCaseInsensitiveContains("sidebar")
        }.first as? UIControl
    }

    private func describe() {
        print(
            "SIDEBAR hidden \(tabs.sidebar.isHidden), layout \(tabs.sidebar.preferredLayout.rawValue), window \(tabs.view.bounds.size), reduce motion \(UIAccessibility.isReduceMotionEnabled)"
        )
        for view in views(under: tabs.view, where: { $0 is UIControl && $0.bounds.width < 80 && !$0.isHidden }).prefix(
            30)
        {
            let frame = Self.frameOnScreen(view)
            guard frame.minY < 90 else { continue }
            print(
                "SIDEBAR control \(type(of: view)) at \(Int(frame.midX)),\(Int(frame.midY)) \(view.accessibilityIdentifier ?? "") \(symbols(in: view).prefix(120))"
            )
        }
        for view in views(under: tabs.view, where: { String(describing: type(of: $0)).contains("Sidebar") }).prefix(12)
        {
            print("SIDEBAR view \(type(of: view)) \(Self.frameOnScreen(view))")
        }
        for case let scroll as UIScrollView in views(under: tabs.view, where: { $0 is UIScrollView }).prefix(12) {
            print(
                "SIDEBAR scroll view \(String(describing: type(of: scroll)).prefix(40)) \(Self.frameOnScreen(scroll)) insets \(scroll.contentInset) adjusted \(scroll.adjustedContentInset) offset \(scroll.contentOffset) content \(scroll.contentSize)"
            )
        }
    }

    /// The curve the system moves the sidebar with, from its layer and those above it.
    private func describeAnimations() {
        var view = sidebarView()
        while let current = view, current !== tabs.view {
            for key in current.layer.animationKeys() ?? [] {
                guard let animation = current.layer.animation(forKey: key) else { continue }
                var words = "\(type(of: current)) \(key) \(type(of: animation)) \(animation.duration) s"
                if let spring = animation as? CASpringAnimation {
                    words +=
                        " mass \(spring.mass) stiffness \(spring.stiffness) damping \(spring.damping) velocity \(spring.initialVelocity)"
                }
                samples.append("SIDEBAR animation \(words)")
            }
            view = current.superview
        }
    }
}

/// An unseen line across the top of a page, from its leading edge to its trailing one, for `DebugSidebarSwitch`.
struct DebugPageEdge: UIViewRepresentable {
    @MainActor static let views = NSHashTable<UIView>.weakObjects()

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        Self.views.add(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 10, height: 1)
    }
}
#endif
