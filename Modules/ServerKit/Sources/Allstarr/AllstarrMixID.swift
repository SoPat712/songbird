import Foundation

/// A mix's id in allstarr's two spellings: its own `mix_<32 hex>` and the retired API's dashed form of the same hex.
/// Pages opened before and after the move to the current API hold one or the other, so a change to a mix is told to
/// both.
public enum AllstarrMixID {
    /// Whether two ids name one mix, whichever spelling each is in.
    public static func matches(_ first: String, _ second: String) -> Bool {
        first == second || spellings(of: first).contains(second)
    }

    /// The retired API's spelling: an id in the current one's (`mix_<32 hex>`) as the dashed id it stands for, any
    /// other as it is.
    public static func dashed(_ id: String) -> String {
        id.hasPrefix("mix_") ? spellings(of: id).last ?? id : id
    }

    static func spellings(of id: String) -> [String] {
        if id.hasPrefix("mix_") {
            let hex = Array(id.dropFirst(4))
            guard hex.count == 32, hex.allSatisfy(\.isHexDigit) else { return [id] }
            let dashed = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(hex[$0]) }.joined(separator: "-")
            return [id, dashed]
        }
        let hex = id.filter { $0 != "-" }
        guard id.count == 36, hex.count == 32, hex.allSatisfy(\.isHexDigit) else { return [id] }
        return [id, "mix_" + hex.lowercased()]
    }
}
