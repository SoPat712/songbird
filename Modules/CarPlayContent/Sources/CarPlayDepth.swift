/// CarPlay refuses a push that would make an audio app's stack deeper than five templates, the tab bar included
/// (CarPlay Developer Guide, "Templates"), and the tap then does nothing.
public enum CarPlayDepth {
    public static let maximum = 5

    /// Where to pop back to so that `adding` more templates fit on a stack of `depth`: an index into the stack, or
    /// nil when they already fit. The tab bar always stays.
    public static func popIndex(depth: Int, adding: Int = 1) -> Int? {
        guard depth > 1, depth + adding > maximum else { return nil }
        return min(depth - 1, max(0, maximum - adding - 1))
    }
}
