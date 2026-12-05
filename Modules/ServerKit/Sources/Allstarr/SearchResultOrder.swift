import SongbirdModels

/// Keeps results the listener has reached in place while allowing later rows to follow server order.
public enum SearchResultOrder {
    /// Retains the current prefix through the viewport, including removed hits, until interaction ends.
    /// The remaining hits use the incoming order without ranking or repeating retained identities.
    public static func shown(
        current: [SearchHit], incoming: [SearchHit], firstBelowViewport: Int, interacting: Bool
    ) -> [SearchHit] {
        let boundary = interacting ? min(current.count, max(0, firstBelowViewport)) : 0
        var seen: Set<String> = []
        let frozen = current.prefix(boundary).filter { seen.insert($0.rankedSearchID).inserted }
        return frozen + incoming.filter { seen.insert($0.rankedSearchID).inserted }
    }
}
