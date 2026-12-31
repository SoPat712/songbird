import Foundation
import Observation
import SwiftUI

/// The sections Home shows and their order, as the listener arranged them.
struct HomeArrangement: Equatable, Sendable {
    /// Every section by its saved name. One that only another version of the app knows keeps its place here.
    private(set) var order: [String]
    private(set) var hidden: Set<String>

    static let normal = HomeArrangement(order: [], hidden: [])

    /// A section missing from `order`, because it came with a later version, goes where it normally stands: after the
    /// section that comes before it on an unarranged Home.
    init(order: [String], hidden: Set<String>) {
        var seen: Set<String> = []
        var names = order.filter { seen.insert($0).inserted }
        var earlier: [String] = []
        for section in HomeLoadingSection.allCases.map(\.rawValue) {
            if !seen.contains(section) {
                let before = earlier.last.flatMap { names.firstIndex(of: $0) }
                names.insert(section, at: before.map { $0 + 1 } ?? 0)
            }
            earlier.append(section)
        }
        self.order = names
        self.hidden = hidden
    }

    /// The sections among `available` in the listener's order, the hidden ones too.
    func sections(of available: Set<HomeLoadingSection>) -> [HomeLoadingSection] {
        order.compactMap(HomeLoadingSection.init).filter(available.contains)
    }

    /// The sections among `available` that Home shows, from the top.
    func shown(of available: Set<HomeLoadingSection>) -> [HomeLoadingSection] {
        sections(of: available).filter(isShown)
    }

    func isShown(_ section: HomeLoadingSection) -> Bool { !hidden.contains(section.rawValue) }

    mutating func setShown(_ section: HomeLoadingSection, _ isShown: Bool) {
        if isShown { hidden.remove(section.rawValue) } else { hidden.insert(section.rawValue) }
    }

    /// Moves sections in the list of those `available`. The others aren't in that list and stay where they are.
    mutating func move(of available: Set<HomeLoadingSection>, from offsets: IndexSet, to destination: Int) {
        var listed = sections(of: available)
        listed.move(fromOffsets: offsets, toOffset: destination)
        var next = listed.makeIterator()
        order = order.map { name in
            guard let section = HomeLoadingSection(rawValue: name), available.contains(section) else { return name }
            return next.next()?.rawValue ?? name
        }
    }
}

extension HomeArrangement: Codable {
    private enum CodingKeys: String, CodingKey {
        case order, hidden
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            order: try values.decode([String].self, forKey: .order),
            hidden: try values.decode(Set<String>.self, forKey: .hidden))
    }
}

/// Each account's arrangement of Home, kept on this device.
@MainActor
@Observable
final class HomeArrangements {
    static let shared = HomeArrangements()

    @ObservationIgnored private let defaults: UserDefaults
    /// The arrangements are read from the defaults, which nothing observes.
    private var changes = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private static func key(_ accountID: UUID?) -> String {
        "home.arrangement.\(accountID?.uuidString ?? "none")"
    }

    func arrangement(for accountID: UUID?) -> HomeArrangement {
        _ = changes
        guard let data = defaults.data(forKey: Self.key(accountID)),
            let saved = try? JSONDecoder().decode(HomeArrangement.self, from: data)
        else { return .normal }
        return saved
    }

    /// Home as it normally is leaves nothing saved, so it goes on following the app's own order.
    func save(_ arrangement: HomeArrangement, for accountID: UUID?) {
        if arrangement == .normal {
            defaults.removeObject(forKey: Self.key(accountID))
        } else if let data = try? JSONEncoder().encode(arrangement) {
            defaults.set(data, forKey: Self.key(accountID))
        }
        changes += 1
    }
}
