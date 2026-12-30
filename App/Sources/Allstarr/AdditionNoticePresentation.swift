import Foundation
import SongbirdModels

/// The words of the notice at the top of the screen while the server adds something to the library, and when it
/// ends: a pill for every step, showing the step while it runs, then the result; a result goes
/// after a few seconds, a problem stays until tapped.
struct AdditionNotice: Equatable {
    enum Kind: Equatable {
        /// On its way; `progress` from 0 to 1 when the server counts its steps.
        case working(progress: Double?)
        case done
        case problem
        /// Something the app did by itself, told once and gone after a few seconds.
        case note(symbol: String)
    }

    var kind: Kind
    var title: String
    var detail: String?

    init(kind: Kind, title: String, detail: String? = nil) {
        self.kind = kind
        self.title = title
        self.detail = detail
    }

    /// The notice for one word from the server about an add, or nil when there is nothing to tell (an add that was
    /// cancelled).
    init?(_ update: AllstarrAdditionUpdate, now: Date = .now) {
        let steps = update.steps
        let isAlbum = steps.unit == .album
        let name =
            steps.title.flatMap { $0.isEmpty ? nil : $0 }
            ?? (isAlbum ? String(localized: "The album") : String(localized: "The song"))
        let reason = Self.sentence(update.reason)
        switch update.state {
        case .adding:
            kind = .working(progress: Self.progress(steps))
            title = String(localized: "Adding \(name)")
            if steps.step == .fetching, let start = steps.waitingUntil, start > now {
                // Waiting its download turn, which can be minutes or the next day: the server's words say whose turn,
                // and otherwise when it starts.
                detail = reason ?? Self.waitingForTurn(until: start, now: now)
            } else {
                // A step this build has no words for is told in the server's own.
                detail = Self.working(steps) ?? reason
            }
        case .added:
            if update.libraryItemId == nil, steps.step == .scanning {
                // The file is in place and the media server hasn't shown it yet: not done for the listener.
                kind = .working(progress: Self.progress(steps))
                title = String(localized: "Adding \(name)")
                detail = Self.words(for: .scanning)
            } else if update.libraryItemId == nil, update.reason == AllstarrAdditionUpdate.unseenReason {
                kind = .done
                title = String(localized: "\(name) was added")
                detail = update.reason
            } else {
                kind = .done
                title = String(localized: "\(name) is in your library")
                detail = nil
            }
        case .needsLook:
            kind = .problem
            if let done = steps.itemsDone, let total = steps.itemsTotal, done > 0, total > done {
                title = String(localized: "Part of \(name) was added")
                detail = reason ?? String(localized: "\(done) of \(total) songs are in your library")
            } else if update.libraryItemId == nil {
                title = String(localized: "\(name) wasn't added")
                detail = reason ?? String(localized: "It needs an OK in the dashboard")
            } else {
                title = String(localized: "\(name) was added")
                detail = reason ?? String(localized: "Part of it needs a look")
            }
        case .failed:
            kind = .problem
            title = String(localized: "\(name) couldn't be added")
            detail = reason
        case .declined:
            kind = .problem
            title = String(localized: "\(name) was declined")
            detail = reason
        case .requested:
            kind = .done
            title = String(localized: "Asked for \(name)")
            detail = String(localized: "Waiting for your server's admin")
        case .waitingForAllowance:
            kind = .done
            title = String(localized: "\(name) will be added later")
            detail = reason ?? String(localized: "It starts by itself when your add allowance frees up")
        case .inLibrary:
            kind = .done
            title = String(localized: "\(name) is already in your library")
            detail = nil
        case .notAdded:
            return nil
        }
    }

    /// Whether the notice says how the add ended, rather than what it is doing.
    var isResult: Bool {
        if case .working = kind { false } else { true }
    }

    /// A reason as words for the listener. The server sends a sentence, or a bare code ("noSource"): the codes the
    /// app knows are spelled out and any other is left out, as it says nothing to the listener.
    static func sentence(_ reason: String?) -> String? {
        guard let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { return nil }
        switch reason {
        case "noSource": return String(localized: "allstarr couldn't find this on any of your services.")
        case "notPermitted": return String(localized: "Your server doesn't let this account add to the library.")
        default: return reason.contains(where: \.isWhitespace) ? reason : nil
        }
    }

    /// "Checking the quality · step 2 of 8", and for an album how many of its songs are in.
    private static func working(_ steps: AllstarrAdditionSteps) -> String? {
        var parts: [String] = []
        if let step = steps.step { parts.append(words(for: step)) }
        if let done = steps.itemsDone, let total = steps.itemsTotal, total > 1 {
            parts.append(String(localized: "\(done) of \(total) songs"))
        } else if let done = steps.stepsDone, let total = steps.stepsTotal, total > 0 {
            parts.append(String(localized: "step \(min(done + 1, total)) of \(total)"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func progress(_ steps: AllstarrAdditionSteps) -> Double? {
        guard let done = steps.stepsDone, let total = steps.stepsTotal, total > 0 else { return nil }
        return min(1, max(0, Double(done) / Double(total)))
    }

    /// "Waiting its turn to download · starts 4:10 PM", with the day when it isn't today.
    static func waitingForTurn(until start: Date, now: Date, calendar: Calendar = .current) -> String {
        let time =
            calendar.isDate(start, inSameDayAs: now)
            ? start.formatted(date: .omitted, time: .shortened)
            : start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        return String(
            localized: "Waiting its turn to download · starts \(time)",
            comment: "A library add waiting for its download turn on a busy service account.")
    }

    static func words(for step: AllstarrAdditionSteps.Step) -> String {
        switch step {
        case .fetching: String(localized: "Getting the music")
        case .checking: String(localized: "Checking the quality")
        case .lyrics: String(localized: "Getting the lyrics")
        case .tagging: String(localized: "Writing its tags")
        case .loudness: String(localized: "Measuring its loudness")
        case .placing: String(localized: "Putting it in your library")
        case .scanning: String(localized: "Waiting for your library to show it")
        }
    }
}

extension AllstarrAdditionUpdate {
    /// How long a library that was told of a new file may take to show it.
    static let patienceWithTheLibrary: Duration = .seconds(600)
    /// The app's own word for it: "in your library" would not be true yet.
    static let unseenReason = String(localized: "Your library doesn't show it yet")

    /// The end of an add whose file is in place, for a library that never says that it shows it: one that isn't scanned,
    /// or passes the file over. Its notice stood on every page for good. Nil for an add that is still being made.
    var endedUnseen: AllstarrAdditionUpdate? {
        guard state == .added, isOnItsWay else { return nil }
        var ended = self
        ended.steps.step = nil
        ended.reason = Self.unseenReason
        return ended
    }
}

/// Which notice is on screen, and which wait behind it when several adds run at once: a result is never replaced
/// by another add's word before it was seen. A tap puts a notice away, not its add: the add's next step, and its
/// result, show again. Hearing the same word twice changes nothing.
struct AdditionNoticeBoard: Equatable {
    struct Shown: Equatable {
        let update: AllstarrAdditionUpdate
        let notice: AdditionNotice
    }

    private(set) var shown: Shown?
    /// The latest word of each other add, oldest first.
    private var waiting: [Shown] = []
    /// By add, the notice that was tapped away, or the result whose time was up. The server may say the same again,
    /// which isn't news.
    private var seen: [String: Shown] = [:]

    /// Takes one word from the server about an add.
    mutating func receive(_ update: AllstarrAdditionUpdate) {
        guard let notice = AdditionNotice(update) else {
            // The add was cancelled: its notice goes with it.
            waiting.removeAll { $0.update.id == update.id }
            seen[update.id] = nil
            if shown?.update.id == update.id { showNext() }
            return
        }
        let said = Shown(update: update, notice: notice)
        if let before = seen[update.id] {
            // An add that just went in is of course in the library.
            if before.notice == notice || (before.update.state == .added && update.state == .inLibrary) { return }
            seen[update.id] = nil
        }
        guard let shown, shown.update.id != update.id else {
            if let shown, shown.notice.isResult, shown.update.state == .added, update.state == .inLibrary { return }
            waiting.removeAll { $0.update.id == update.id }
            self.shown = said
            return
        }
        let isKnown = waiting.contains { $0.update.id == update.id }
        if !shown.notice.isResult, notice.isResult || !isKnown {
            // A result, or an add just started, comes before what another add is doing.
            waiting.removeAll { $0.update.id == update.id }
            waiting.append(shown)
            self.shown = said
        } else if let index = waiting.firstIndex(where: { $0.update.id == update.id }) {
            waiting[index] = said
        } else {
            waiting.append(said)
        }
    }

    /// Takes what is new in the store's words since `before`; none at all, as after an account change, takes every
    /// notice down.
    mutating func follow(_ updates: [AllstarrAdditionUpdate], since before: [AllstarrAdditionUpdate]) {
        guard !updates.isEmpty else {
            self = AdditionNoticeBoard()
            return
        }
        for update in updates where !before.contains(update) { receive(update) }
    }

    /// The listener tapped the notice: it leaves, and what it said is returned.
    mutating func tap() -> Shown? {
        guard let tapped = shown else { return nil }
        seen[tapped.update.id] = tapped
        // Putting away what an add is doing puts away the other adds' steps too, or each tap would bring up the next.
        if !tapped.notice.isResult { waiting.removeAll { !$0.notice.isResult } }
        showNext()
        return tapped
    }

    /// A notice's time is up. Only the notice that was timed leaves; a newer one stays.
    mutating func leave(_ timed: Shown) {
        guard shown == timed else { return }
        if timed.notice.isResult { seen[timed.update.id] = timed }
        showNext()
    }

    /// Results first, in the order they came, then the add heard from last.
    private mutating func showNext() {
        if let index = waiting.firstIndex(where: \.notice.isResult) {
            shown = waiting.remove(at: index)
        } else {
            shown = waiting.popLast()
        }
    }
}
