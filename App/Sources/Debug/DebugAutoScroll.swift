#if DEBUG
import UIKit

/// `-SongbirdDebugAutoScroll <seconds>`: once a tour route's page is ready, scrolls the page's largest scroll view
/// down for that long at a quick flick's speed and back up again, marking each half for the hitch probe
/// (`-SongbirdDebugHitches`). Touches don't reach the shared simulator, so this is how a long list's scrolling is
/// timed there; `-SongbirdDebugAutoScrollSpeed` sets points per second (2400 when absent).
@MainActor
enum DebugAutoScroll {
    private static var hasStarted = false

    static func startIfRequested() {
        let seconds = UserDefaults.standard.double(forKey: "SongbirdDebugAutoScroll")
        guard seconds > 0, !hasStarted else { return }
        hasStarted = true
        let stored = UserDefaults.standard.double(forKey: "SongbirdDebugAutoScrollSpeed")
        let speed = stored > 0 ? stored : 2400
        Task { @MainActor in
            // Lets the first rows' entrance finish, so the scroll measures scrolling.
            try? await Task.sleep(for: .seconds(2))
            DebugHitchProbe.startIfRequested()
            guard let scrollView = largestScrollView() else {
                print("AUTOSCROLL no scroll view")
                return
            }
            print("AUTOSCROLL content \(Int(scrollView.contentSize.height)) pt")
            DebugHitchProbe.mark("scroll down")
            await scroll(scrollView, speed: speed, seconds: seconds)
            // `-SongbirdDebugAutoScrollStay`: only down, to see whether the page keeps its place in what comes after.
            if !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugAutoScrollStay") {
                DebugHitchProbe.mark("scroll up")
                await scroll(scrollView, speed: -speed, seconds: seconds)
            }
            DebugHitchProbe.mark("scroll done")
            print("AUTOSCROLL done")
        }
    }

    /// Moves the offset each display frame by the time that has passed, as a finger's scroll would, and stops at
    /// either end. Lazy stacks see a moving offset either way, so the rows they build are the ones a flick builds.
    private static func scroll(_ scrollView: UIScrollView, speed: Double, seconds: Double) async {
        let start = CACurrentMediaTime()
        let origin = scrollView.contentOffset.y
        while CACurrentMediaTime() - start < seconds {
            try? await Task.sleep(for: .milliseconds(8))
            let top = -scrollView.adjustedContentInset.top
            let bottom = max(
                top,
                scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
            )
            let wanted = origin + speed * (CACurrentMediaTime() - start)
            scrollView.contentOffset.y = min(bottom, max(top, wanted))
        }
    }

    private static func largestScrollView() -> UIScrollView? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { !$0.isHidden }
        var best: UIScrollView?
        func visit(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.window != nil, !scroll.isHidden,
                scroll.contentSize.height > scroll.bounds.height,
                scroll.contentSize.height > (best?.contentSize.height ?? 0)
            {
                best = scroll
            }
            view.subviews.forEach(visit)
        }
        windows.forEach(visit)
        return best
    }
}
#endif
