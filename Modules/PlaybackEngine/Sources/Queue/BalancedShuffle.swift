import Foundation
import SongbirdModels

/// Random orders in which an artist's songs keep their distance, and among those the songs of an album. Plain chance puts
/// two songs by one artist next to each other about four times in fifty songs by ten artists, which nobody takes for
/// random.
///
/// Each artist's songs are spread evenly over the list from a random start, and each is moved a little:
/// https://keyj.emphy.de/?p=66, https://engineering.atspotify.com/2014/02/how-to-shuffle-songs
enum BalancedShuffle {
    /// The order to play `tracks` in after `previous`. Two neighbours are by the same artist only as often as the mix
    /// leaves no other way. Songs all by one artist come in plain random order.
    static func order(
        of tracks: [PlayableTrack], after previous: PlayableTrack?, using generator: inout some RandomNumberGenerator
    ) -> [Int] {
        var order = Array(tracks.indices)
        order.shuffle(using: &generator)
        let artists = Groups(order, by: { tracks[$0].firstArtist }, spelling: \.comparable)
        guard artists.members.count > 1 else { return order }
        let playing = artists.number(of: previous?.firstArtist)
        var songs: [[Int]] = []
        songs.reserveCapacity(artists.members.count)
        for (artist, members) in artists.members.enumerated() {
            let albums = Groups(members, by: { tracks[$0].albumId ?? tracks[$0].album }, spelling: \.self)
            let album = artist == playing ? albums.number(of: previous?.albumId ?? previous?.album) : nil
            songs.append(
                albums.members.count > 1 ? spread(albums.members, after: album, using: &generator) : members)
        }
        return spread(songs, after: playing, using: &generator)
    }

    /// The order for a new round of a repeated list. It begins with a song by another artist than `previous`, and each of
    /// those is as likely to be the first as any other.
    static func round(
        of tracks: [PlayableTrack], after previous: PlayableTrack?, using generator: inout some RandomNumberGenerator
    ) -> [Int] {
        var rest = Array(tracks.indices)
        let artists = Groups(rest, by: { tracks[$0].firstArtist }, spelling: \.comparable)
        let last = artists.number(of: previous?.firstArtist)
        // An artist with more than half of the songs has to come first, or two of theirs end up side by side.
        let needed = artists.members.indices.first { $0 != last && artists.members[$0].count * 2 > tracks.count }
        let unsuited = needed == nil ? Set(last.map { artists.members[$0] } ?? []) : []
        let suited = needed.map { artists.members[$0] } ?? rest.filter { !unsuited.contains($0) }
        guard let first = (suited.isEmpty ? rest : suited).randomElement(using: &generator) else { return [] }
        rest.remove(at: first)
        return [first] + order(of: rest.map { tracks[$0] }, after: tracks[first], using: &generator).map { rest[$0] }
    }

    /// Random places for `additions` in a list of `count` songs that keeps its own order, first to last. A place is the
    /// number of the list's songs that come before it. `artistAt` is also asked for −1 and `count`: who plays before and
    /// after the list. An addition that would land beside its own artist gives way to another one or moves on a little,
    /// and stays where it is when neither helps.
    static func places<Song>(
        for additions: [Song], among count: Int, artistOf: (Song) -> String?, artistAt: (Int) -> String?,
        using generator: inout some RandomNumberGenerator
    ) -> [(place: Int, song: Song)] {
        var positions: Set<Int> = []
        positions.reserveCapacity(additions.count)
        // Floyd sampling chooses a uniform subset with one draw per new song, however long the list is.
        for upper in count..<(count + additions.count) {
            let position = Int.random(in: 0...upper, using: &generator)
            if !positions.insert(position).inserted { positions.insert(upper) }
        }
        var shuffled = additions
        shuffled.shuffle(using: &generator)
        var waiting = shuffled.reversed().map { (song: $0, artist: artistOf($0)) }
        var placed: [(place: Int, song: Song)] = []
        placed.reserveCapacity(additions.count)
        var last: (place: Int, artist: String?)?

        for (index, position) in positions.sorted().enumerated() {
            let planned = max(position - index, last?.place ?? 0)
            func fits(_ artist: String?, _ place: Int) -> Bool {
                guard let artist else { return true }
                let before = last.flatMap { $0.place == place ? $0 : nil }.map(\.artist) ?? artistAt(place - 1)
                return artist != before && artist != artistAt(place)
            }
            let nearest = waiting.indices.suffix(reach).last { fits(waiting[$0].artist, planned) }
            let next = waiting.remove(at: nearest ?? waiting.count - 1)
            let place =
                nearest != nil
                ? planned : (planned...min(count, planned + reach)).first { fits(next.artist, $0) } ?? planned
            placed.append((place, next.song))
            last = (place, next.artist)
        }
        return placed
    }

    /// How many waiting songs, and how many places further on, are tried for one that would land beside its own artist.
    private static let reach = 32

    /// One order of all `groups`' members, each group's own in the order given. Two of a group follow each other only as
    /// often as the numbers leave no other way. `previous` is the group of what plays before.
    private static func spread(
        _ groups: [[Int]], after previous: Int?, using generator: inout some RandomNumberGenerator
    ) -> [Int] {
        var spots: [(at: Double, group: Int)] = []
        spots.reserveCapacity(groups.reduce(0) { $0 + $1.count })
        for (group, members) in groups.enumerated() where !members.isEmpty {
            // What plays before counts as the group's first, so the next of its songs is a whole distance away.
            let distance = 1 / Double(members.count + (group == previous ? 1 : 0))
            let start = group == previous ? 1 : Double.random(in: 0..<1, using: &generator)
            for index in members.indices {
                let shift = Double.random(in: -0.25...0.25, using: &generator)
                spots.append(((start + Double(index) + shift) * distance, group))
            }
        }
        spots.sort { $0.at < $1.at }

        var left = groups.map(\.count)
        // How many groups have so many members left, to know the largest one at every step.
        var sizes = [Int](repeating: 0, count: (left.max() ?? 0) + 1)
        for count in left { sizes[count] += 1 }
        var most = sizes.count - 1
        var largest = 0
        var last = previous
        var next = 0
        // Spots passed over because their group had just played. They are all one group's: its next song comes as soon as
        // another has played.
        var delayed: (group: Int, spots: Int) = (0, 0)
        // Members taken ahead of their spots, which are left out later.
        var early = [Int](repeating: 0, count: groups.count)
        var order: [Int] = []
        order.reserveCapacity(spots.count)

        while order.count < spots.count {
            while sizes[most] == 0 { most -= 1 }
            // A group with more than half of what's left has to play every other time from here on.
            let isUneven = most * 2 > spots.count - order.count
            if isUneven, left[largest] != most { largest = left.firstIndex(of: most) ?? largest }

            let group: Int
            if isUneven, largest != last {
                group = largest
                if delayed.spots > 0, delayed.group == group { delayed.spots -= 1 } else { early[group] += 1 }
            } else if delayed.spots > 0, isUneven || delayed.group != last {
                group = delayed.group
                delayed.spots -= 1
            } else {
                while true {
                    let spot = spots[next].group
                    if early[spot] > 0 {
                        early[spot] -= 1
                    } else if spot == last, !isUneven {
                        delayed = (spot, delayed.spots + 1)
                    } else {
                        break
                    }
                    next += 1
                }
                group = spots[next].group
                next += 1
            }
            order.append(groups[group][groups[group].count - left[group]])
            sizes[left[group]] -= 1
            left[group] -= 1
            sizes[left[group]] += 1
            last = group
        }
        return order
    }

    /// Songs that belong together, such as an artist's. One without a name is on its own.
    private struct Groups {
        private(set) var members: [[Int]] = []
        private var numbers: [String: Int] = [:]
        private let spelling: (String) -> String

        /// `spelling` gives the names that mean the same one spelling. It is asked once for each different name.
        init(_ songs: [Int], by name: (Int) -> String?, spelling: @escaping (String) -> String) {
            self.spelling = spelling
            for song in songs {
                let name = name(song)
                if let number = name.flatMap({ numbers[$0] }) {
                    members[number].append(song)
                    continue
                }
                let spelled = name.map(spelling)
                let number = spelled.flatMap { numbers[$0] } ?? members.count
                if number == members.count { members.append([]) }
                members[number].append(song)
                if let name, let spelled {
                    numbers[name] = number
                    numbers[spelled] = number
                }
            }
        }

        func number(of name: String?) -> Int? { name.flatMap { numbers[$0] ?? numbers[spelling($0)] } }
    }
}

extension PlayableTrack {
    /// Whom a shuffle counts the song for: the first of its artists, by name, since each service has ids of its own.
    fileprivate var firstArtist: String? {
        let name = artists?.first?.name ?? artist
        return name.isEmpty ? nil : name
    }

    var shuffleArtist: String? { firstArtist?.comparable }
}

extension String {
    /// The name without the differences that servers and services make in it.
    fileprivate var comparable: String { folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
}
