import CoreGraphics

/// Where a picture that fills a frame of another shape goes, to have a given part of it in the middle.
enum ArtworkFocus {
    /// How far to move the picture from being centered. It always covers the frame, so a part near its edge comes only as
    /// near to the middle as that allows.
    static func offset(to focus: CGPoint, of picture: CGSize, in frame: CGSize) -> CGSize {
        guard picture.width > 0, picture.height > 0 else { return .zero }
        let scale = max(frame.width / picture.width, frame.height / picture.height)
        func move(_ focus: CGFloat, _ picture: CGFloat, _ frame: CGFloat) -> CGFloat {
            let room = max(0, (picture * scale - frame) / 2)
            return min(room, max(-room, (0.5 - focus) * picture * scale))
        }
        return CGSize(
            width: move(focus.x, picture.width, frame.width), height: move(focus.y, picture.height, frame.height))
    }
}
