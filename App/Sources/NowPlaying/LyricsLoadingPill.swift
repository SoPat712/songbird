import CoreGraphics

/// The capsule the loading dots merge into, which stretches to the first line and dissolves there.
struct LyricsLoadingPill: Equatable {
    /// The three dots' own size.
    let dotSize: CGFloat
    /// Where it starts: the middle of its leading edge.
    let origin: CGPoint

    /// Without a line to stretch to it stays short, and it never stands upright: a white capsule taller than wide
    /// says nothing about the text that follows.
    func frame(stretchedTo line: CGRect?, by stretch: CGFloat) -> CGRect {
        let short = CGSize(width: dotSize * 2.8, height: dotSize)
        guard let line else {
            return CGRect(x: origin.x, y: origin.y - short.height / 2, width: short.width, height: short.height)
        }
        let width = short.width + (line.width - short.width) * stretch
        let height = min(width, short.height + (max(1, line.height - 6) - short.height) * stretch)
        let midX = origin.x + short.width / 2 + (line.midX - origin.x - short.width / 2) * stretch
        let midY = origin.y + (line.midY - origin.y) * stretch
        return CGRect(x: midX - width / 2, y: midY - height / 2, width: width, height: height)
    }
}
