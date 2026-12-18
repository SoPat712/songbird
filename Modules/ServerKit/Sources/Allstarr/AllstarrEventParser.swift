import Foundation
import SongbirdModels

/// Incremental SSE framing; byte buffering preserves UTF-8 scalars split across network chunks.
///
/// It reads both of allstarr's streams. The retired API's named a song by the one id it was reported with (`itemId`);
/// the current one names it by its own id and the others it answers to (`trackId`, `aliases`), and since the app keys
/// what it holds by the id it plays, such an event is given out once per id.
struct AllstarrEventParser: Sendable {
    /// What a frame says: something about the stream itself, or an event.
    enum Output: Equatable, Sendable {
        /// The connection is live, sent after replaying what the cursor missed (the retired API sent it at once).
        case ready
        /// The cursor was unknown or too old to replay from, so state has to be read again.
        case resync
        case event(AllstarrEvent)
    }

    /// The `id` of the last frame read: the cursor a connection resumes from.
    private(set) var lastEventID: String?
    private var frameID: String?
    private var line: [UInt8] = []
    private var eventName = ""
    private var dataLines: [String] = []
    private var afterCarriageReturn = false
    private var firstLine = true
    private var frameBytes = 0
    private var oversized = false
    private var discardedLine = false
    private let maximumFrameBytes = 256 * 1024

    /// The events in these bytes; a frame about the stream (ready, resync) reads as a resync.
    mutating func append(_ data: Data) -> [AllstarrEvent] {
        data.flatMap { frames($0) }.map { output in
            switch output {
            case .ready, .resync: .resync
            case .event(let event): event
            }
        }
    }

    mutating func frames(_ byte: UInt8) -> [Output] {
        if afterCarriageReturn {
            afterCarriageReturn = false
            if byte == 10 { return [] }
        }
        if byte == 13 || byte == 10 {
            afterCarriageReturn = byte == 13
            return finishLine()
        }
        frameBytes += 1
        if frameBytes > maximumFrameBytes {
            oversized = true
            discardedLine = true
            line.removeAll(keepingCapacity: true)
        } else {
            line.append(byte)
        }
        return []
    }

    private mutating func finishLine() -> [Output] {
        let wasDiscarded = discardedLine
        discardedLine = false
        var text = String(decoding: line, as: UTF8.self)
        line.removeAll(keepingCapacity: true)
        if firstLine {
            firstLine = false
            if text.hasPrefix("\u{feff}") { text.removeFirst() }
        }
        if text.isEmpty && !wasDiscarded {
            defer {
                eventName = ""
                dataLines.removeAll(keepingCapacity: true)
                frameBytes = 0
                oversized = false
                frameID = nil
            }
            // A frame's id is the cursor whether or not this build reads its event.
            if let frameID, !oversized { lastEventID = frameID }
            guard !oversized, !dataLines.isEmpty else { return [] }
            return decodeEvent(name: eventName, data: dataLines.joined(separator: "\n"))
        }
        guard !oversized, !text.hasPrefix(":") else { return [] }
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let field = parts[0]
        var value = parts.count == 2 ? String(parts[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        switch field {
        case "event": eventName = value
        case "data": dataLines.append(value)
        case "id": frameID = value
        default: break
        }
        return []
    }

    private struct Payload: Decodable {
        var id: LenientText?
        var itemId: String?
        /// The song's own id and the others it answers to.
        var trackId: String?
        var aliases: [String]?
        var state: String?
        var progress: Double?
        var revision: AllstarrLyricsRevision?
        var mixId: String?
        var playlistId: String?
        /// The media server's id for a mix's playlist, which the app opens it by; `playlistId` is allstarr's own.
        var playlistLibraryId: String?
        var count: Int?
        var libraryItemId: String?
        var reason: LenientText?
        /// A library add or request comes under `row`; the retired API had its fields at the top.
        var row: Row?
        var field: String?
        /// `track.updated`: the song as it now stands, and which of its facts changed.
        var track: Track?
        var changed: [String]?
        var trackGainDb: Float?

        /// Every id the event's song is known by, the one it was reported with first.
        var songIDs: [String] {
            var seen: Set<String> = []
            return
                ([itemId, trackId, track?.libraryItemId, track?.id].compactMap { $0 } + (aliases ?? [])
                + (track?.aliases ?? []))
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }

        var libraryRow: Row {
            row
                ?? Row(
                    id: id, itemId: itemId, state: state, progress: progress, libraryItemId: libraryItemId,
                    reason: reason)
        }
    }

    private struct Track: Decodable {
        var id: String?
        var aliases: [String]?
        var libraryItemId: String?
        var trackGainDb: Float?
    }

    private struct Row: Decodable {
        var id: LenientText?
        var itemId: String?
        var state: String?
        var progress: Double?
        var libraryItemId: String?
        var reason: LenientText?
        var unit: String?
        var title: String?
        var artist: String?
        var step: String?
        var heldAt: String?
        var stepsDone: Int?
        var stepsTotal: Int?
        var itemsDone: Int?
        var itemsTotal: Int?
        var waitingUntil: String?

        /// What the row says of itself where the server has `additionSteps`; nil when it says none of it. The unit
        /// alone doesn't count: every server sends that.
        var steps: AllstarrAdditionSteps? {
            var steps = AllstarrAdditionSteps(
                title: title, artist: artist, step: step.flatMap(AllstarrAdditionSteps.Step.init(rawValue:)),
                heldAt: heldAt.flatMap(AllstarrAdditionSteps.Step.init(rawValue:)),
                stepsDone: stepsDone, stepsTotal: stepsTotal, itemsDone: itemsDone, itemsTotal: itemsTotal,
                waitingUntil: waitingUntil.flatMap { try? ServerDateTranscoder().decode($0) }
            )
            guard steps != AllstarrAdditionSteps() else { return nil }
            steps.unit = unit.flatMap(AllstarrLibraryUnit.init(rawValue:))
            return steps
        }
    }

    /// Only library events use `id` and `reason`. Whatever type another event sends under those names, it must not
    /// stop that event decoding, so a number is read as text and anything else as missing.
    private struct LenientText: Decodable {
        let value: String?

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                value = text
            } else if let number = try? container.decode(Int64.self) {
                value = String(number)
            } else {
                value = nil
            }
        }
    }

    private func decodeEvent(name: String, data: String) -> [Output] {
        guard let value = try? JSONDecoder().decode(Payload.self, from: Data(data.utf8)) else { return [] }
        return events(name: name, value: value)
    }

    private func events(name: String, value: Payload) -> [Output] {
        switch name {
        case "ready": return [.ready]
        case "resync": return [.resync]
        case "keep.updated":
            guard let raw = value.state, let state = AllstarrKeepState(rawValue: raw) else { return [] }
            return value.songIDs.map { .event(.keepUpdated(itemId: $0, state: state, progress: value.progress)) }
        case "match.updated":
            guard let state = value.state else { return [] }
            return value.songIDs.map { .event(.matchUpdated(itemId: $0, state: state)) }
        case "lyrics.updated":
            guard let revision = value.revision else { return [] }
            return value.songIDs.map { .event(.lyricsUpdated(itemId: $0, revision: revision)) }
        case "playback.updated":
            return value.songIDs.map { .event(.playbackUpdated(itemId: $0)) }
        case "preferences.updated":
            guard let field = value.field else { return [] }
            return [.event(.preferencesUpdated(field: field))]
        case "track.updated":
            // Other changes to a song arrive with their own events; this one is read for its loudness alone.
            guard value.changed?.contains("loudness") == true,
                let gain = value.track?.trackGainDb ?? value.trackGainDb, gain.isFinite
            else { return [] }
            return value.songIDs.map { .event(.trackLoudnessUpdated(itemId: $0, trackGain: gain)) }
        default:
            return single(name: name, value: value).map { [.event($0)] } ?? []
        }
    }

    private func single(name: String, value: Payload) -> AllstarrEvent? {
        switch name {
        case "mix.updated":
            guard let id = value.mixId else { return nil }
            return .mixUpdated(mixId: id, playlistId: value.playlistLibraryId ?? value.playlistId)
        case "releases.updated":
            guard let count = value.count else { return nil }
            return .releasesUpdated(count: count)
        // allstarr ships these as libraryAddition.updated and libraryRequest.updated; the dotted names were the
        // proposal's and are still read.
        case "libraryAddition.updated", "library.addition.updated":
            // A state a newer allstarr added is left out rather than guessed at; the next list load has it.
            let row = value.libraryRow
            guard let id = row.id?.value, let itemId = row.itemId, let raw = row.state,
                let state = AllstarrLibraryState.State(serverValue: raw)
            else { return nil }
            return .libraryAdditionUpdated(
                id: id, itemId: itemId, state: state, progress: row.progress,
                libraryItemId: row.libraryItemId, reason: row.reason?.value, steps: row.steps
            )
        case "libraryRequest.updated", "library.request.updated":
            let row = value.libraryRow
            guard let id = row.id?.value, let itemId = row.itemId, let raw = row.state,
                let state = AllstarrLibraryState.State(serverValue: raw)
            else { return nil }
            return .libraryRequestUpdated(id: id, itemId: itemId, state: state)
        default: return nil
        }
    }
}
