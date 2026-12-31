import Foundation
import Synchronization

// Immutable branches let queue snapshots share untouched pages during shuffled insertion.
struct QueueSequence<Element: Codable & Equatable & Sendable>: Sequence, Codable, Equatable, Sendable {
    fileprivate indirect enum Node: Sendable {
        case leaf([Element])
        case branch(Node, Node, count: Int, height: Int)

        var count: Int {
            switch self {
            case .leaf(let values): values.count
            case .branch(_, _, let count, _): count
            }
        }

        var height: Int {
            switch self {
            case .leaf: 1
            case .branch(_, _, _, let height): height
            }
        }
    }

    private final class ArrayCache: Sendable {
        let value = Mutex<[Element]?>(nil)
    }

    private var cache = ArrayCache()
    private var root: Node? {
        didSet { cache = ArrayCache() }
    }
    private static var leafCapacity: Int { 64 }

    init(_ elements: [Element] = []) {
        root = Self.build(elements[...])
    }

    var count: Int { root?.count ?? 0 }
    var underestimatedCount: Int { count }

    var first: Element? {
        var node = root
        while let current = node {
            switch current {
            case .leaf(let values): return values.first
            case .branch(let left, _, _, _): node = left
            }
        }
        return nil
    }

    var elements: [Element] {
        if let saved = cache.value.withLock({ $0 }) { return saved }
        // Build outside the lock so display reads never wait for background serialization.
        let result = Array(self)
        return cache.value.withLock {
            if let saved = $0 { return saved }
            $0 = result
            return result
        }
    }

    mutating func append(contentsOf elements: [Element]) {
        root = Self.join(root, Self.build(elements[...]))
    }

    /// Adds `additions` at random places among the others, which keep their order. `last` is the artist that plays before
    /// the first of them.
    mutating func insertShuffled(
        _ additions: [Element], artistOf: (Element) -> String? = { _ in nil }, after last: String? = nil,
        using generator: inout some RandomNumberGenerator
    ) {
        guard !additions.isEmpty else { return }
        let existing = root
        let places = BalancedShuffle.places(
            for: additions, among: count, artistOf: artistOf,
            artistAt: { $0 < 0 ? last : Self.element(at: $0, in: existing).flatMap(artistOf) }, using: &generator)
        for (index, addition) in places.enumerated() {
            let parts = Self.split(root, at: addition.place + index)
            root = Self.join(Self.join(parts.left, .leaf([addition.song])), parts.right)
        }
    }

    private static func element(at index: Int, in root: Node?) -> Element? {
        var node = root
        var index = index
        while let current = node {
            switch current {
            case .leaf(let values): return values.indices.contains(index) ? values[index] : nil
            case .branch(let left, let right, _, _):
                node = index < left.count ? left : right
                if index >= left.count { index -= left.count }
            }
        }
        return nil
    }

    struct Iterator: IteratorProtocol {
        fileprivate var pending: [Node]
        private var leaf: IndexingIterator<[Element]> = [].makeIterator()

        fileprivate init(root: Node?) {
            pending = root.map { [$0] } ?? []
        }

        mutating func next() -> Element? {
            while true {
                if let value = leaf.next() { return value }
                guard let node = pending.popLast() else { return nil }
                switch node {
                case .leaf(let values): leaf = values.makeIterator()
                case .branch(let left, let right, _, _):
                    pending.append(right)
                    pending.append(left)
                }
            }
        }
    }

    func makeIterator() -> Iterator { Iterator(root: root) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.count == rhs.count && lhs.elementsEqual(rhs)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(try container.decode([Element].self))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(elements)
    }

    private static func build(_ elements: ArraySlice<Element>) -> Node? {
        guard !elements.isEmpty else { return nil }
        if elements.count <= leafCapacity { return .leaf(Array(elements)) }
        let middle = elements.startIndex + elements.count / 2
        return branch(build(elements[..<middle])!, build(elements[middle...])!)
    }

    private static func branch(_ left: Node, _ right: Node) -> Node {
        .branch(left, right, count: left.count + right.count, height: Swift.max(left.height, right.height) + 1)
    }

    private static func join(_ left: Node?, _ right: Node?) -> Node? {
        guard let left else { return right }
        guard let right else { return left }
        if case .leaf(let leftValues) = left, case .leaf(let rightValues) = right,
            leftValues.count + rightValues.count <= leafCapacity
        {
            return .leaf(leftValues + rightValues)
        }
        if left.height > right.height + 1, case .branch(let outer, let inner, _, _) = left {
            return balance(outer, join(inner, right)!)
        }
        if right.height > left.height + 1, case .branch(let inner, let outer, _, _) = right {
            return balance(join(left, inner)!, outer)
        }
        return branch(left, right)
    }

    private static func balance(_ left: Node, _ right: Node) -> Node {
        if left.height > right.height + 1, case .branch(let outer, let inner, _, _) = left {
            if inner.height > outer.height, case .branch(let innerLeft, let innerRight, _, _) = inner {
                return branch(branch(outer, innerLeft), branch(innerRight, right))
            }
            return branch(outer, branch(inner, right))
        }
        if right.height > left.height + 1, case .branch(let inner, let outer, _, _) = right {
            if inner.height > outer.height, case .branch(let innerLeft, let innerRight, _, _) = inner {
                return branch(branch(left, innerLeft), branch(innerRight, outer))
            }
            return branch(branch(left, inner), outer)
        }
        return branch(left, right)
    }

    private static func split(_ node: Node?, at index: Int) -> (left: Node?, right: Node?) {
        guard let node else { return (nil, nil) }
        if index == 0 { return (nil, node) }
        if index == node.count { return (node, nil) }
        switch node {
        case .leaf(let values):
            return (.leaf(Array(values[..<index])), .leaf(Array(values[index...])))
        case .branch(let left, let right, _, _):
            if index < left.count {
                let parts = split(left, at: index)
                return (parts.left, join(parts.right, right))
            }
            let parts = split(right, at: index - left.count)
            return (join(left, parts.left), parts.right)
        }
    }
}
