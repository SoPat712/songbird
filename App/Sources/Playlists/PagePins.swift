import ServerKit

/// A page's pin under every id it may have been saved with. The server can answer with another id than the page was
/// opened with, and a menu that knew only the answer offered to pin the page a second time.
struct PagePins {
    /// The server's answer first: that is the id it knows the thing by from now on.
    let candidates: [PlaylistPin]

    init(_ pin: PlaylistPin, openedAs opened: PlaylistPin? = nil) {
        candidates = [pin, opened].compactMap { $0 }
    }

    /// What "Pin to Top" pins; nil where the page wouldn't open again after a restart.
    var toPin: PlaylistPin? { candidates.first(where: \.isPinnable) }

    /// What "Unpin" removes.
    func pinned(among pins: [PlaylistPin]) -> [PlaylistPin] {
        pins.filter { pin in candidates.contains { $0.reference == pin.reference } }
    }
}
