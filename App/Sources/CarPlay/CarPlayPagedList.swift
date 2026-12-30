import CarPlay
import CarPlayContent

/// A list shown a page at a time, ending in More… while there's more. A list that reaches the car's item limit
/// continues in a new one rather than growing. Rows already known (a cached page, or a whole album) show
/// first; the server's first page replaces them in place when it arrives.
@MainActor
final class CarPlayPagedList<Item: Identifiable & Equatable & Sendable>: CarPlayLimitedList where Item.ID == String {
    typealias Fetch = @MainActor (_ startIndex: Int, _ limit: Int) async throws -> (items: [Item], total: Int)
    typealias MakeRow =
        @MainActor (
            _ context: CarPlayContext, _ item: Item, _ index: Int, _ list: CarPlayPagedList<Item>
        ) -> CarPlayRow
    /// Joins a page to the items before it, giving each an id of its own.
    typealias Join = @MainActor (_ loaded: [Item], _ next: [Item]) -> [Item]

    static var pageSize: Int { 100 }

    let list: CarPlayList
    /// Where `items` start in the whole list.
    let base: Int
    private(set) var items: [Item]
    /// Where the next page starts on the server. Not after the last item: one the list already has is left out of it,
    /// and counting from the items asked for the same last song again at every More….
    private(set) var nextStart: Int
    /// The whole list's length, nil until the server says.
    private(set) var total: Int?
    /// Called with each first page the server returns, so it can be cached.
    var onFirstPage: (@MainActor (_ items: [Item], _ total: Int) async -> Void)?
    private let title: String?
    private let header: String?
    /// What the page is and its Play and Shuffle, once there is a song to play. A continued list goes without.
    private let top: CarPlayPageTop?
    private let leading: [CarPlayListSection]
    private let empty: CarPlayMessage
    private let fetch: Fetch?
    private let join: Join
    private let makeRow: MakeRow
    private weak var context: CarPlayContext?
    private var isLoading = false
    private var hasFailed = false
    /// A More… tapped while the first page was being asked for again; it loads once that answer is in, instead of
    /// the tap doing nothing.
    private var moreAfterRefresh: (() -> Void)?
    private var isRefreshing = false

    /// `list` is a tab's own list to show the rows in; without it they get a page of their own.
    init(
        title: String?, in list: CarPlayList? = nil, context: CarPlayContext, base: Int = 0, items: [Item] = [],
        nextStart: Int? = nil,
        total: Int? = nil, top: CarPlayPageTop? = nil, header: String? = nil, leading: [CarPlayListSection] = [],
        empty: CarPlayMessage,
        fetch: Fetch?, join: @escaping Join = { $0 + $1 }, makeRow: @escaping MakeRow
    ) {
        self.nextStart = nextStart ?? base + items.count
        let items = Self.unique(items)
        self.list = list ?? CarPlayList(title: title, context: context)
        self.title = title
        self.context = context
        self.base = base
        self.items = items
        self.total = fetch == nil ? base + items.count : total
        self.header = header
        self.top = top
        self.leading = (top.map { [CarPlayListSection(rows: $0.rows)] } ?? []) + leading
        self.empty = empty
        self.fetch = fetch
        self.join = join
        self.makeRow = makeRow
        render()
        context.followLimit(self)
    }

    func limitChanged() { render() }

    /// Replaces the rows, as when a fresh copy of a cached album arrives; unchanged rows change nothing.
    func replace(_ items: [Item], total: Int? = nil) {
        let items = Self.unique(items)
        let total = fetch == nil ? base + items.count : total
        guard items != self.items || total != self.total else { return }
        self.items = items
        self.total = total
        nextStart = base + items.count
        hasFailed = false
        render()
    }

    /// Asks the server for this list's first page and shows it in place of what's there.
    func refresh() {
        guard let fetch, !isLoading else { return }
        isLoading = true
        isRefreshing = true
        hasFailed = false
        if items.isEmpty { render() }
        let limit = max(1, min(Self.pageSize, capacity - 1))
        let start = items.isEmpty ? nextStart : base
        Task { [weak self] in
            do {
                let page = try await fetch(start, limit)
                guard let self else { return }
                self.isLoading = false
                let items = Self.unique(self.join([], page.items))
                let changed = items != self.items || page.total != self.total
                self.items = items
                self.nextStart = start + page.items.count
                self.total = page.total
                if changed || items.isEmpty { self.render() }
                self.runMoreAfterRefresh()
                if self.base == 0 { await self.onFirstPage?(items, page.total) }
            } catch {
                guard let self else { return }
                self.isLoading = false
                guard !(error is CancellationError) else { return self.runMoreAfterRefresh() }
                self.hasFailed = true
                if self.items.isEmpty { self.render() }
                self.runMoreAfterRefresh()
            }
        }
    }

    private var capacity: Int {
        (context?.maximumItemCount ?? 100) - leading.reduce(0) { $0 + $1.rows.count }
    }

    private func render() {
        guard let context else { return }
        let layout = CarPlayPaging.layout(
            loaded: items.count, total: total.map { items.count + max(0, $0 - nextStart) }, maximumItemCount: capacity)
        var rows = items.prefix(layout.visibleCount).enumerated().map { offset, item in
            makeRow(context, item, base + offset, self)
        }
        switch layout.end {
        case .none: break
        case .more:
            rows.append(
                context.moreRow { [weak self] done in
                    guard let self else { return done() }
                    self.loadMore(done)
                })
        case .continued:
            let shown = layout.visibleCount
            rows.append(
                context.moreRow { [weak self] done in
                    guard let self else { return done() }
                    self.continueInNewList(after: shown, done)
                })
        }
        if rows.isEmpty, top != nil || leading.allSatisfy(\.rows.isEmpty) {
            if isLoading {
                list.showEmpty(.loading)
            } else if hasFailed {
                list.showEmpty(.failed)
            } else {
                list.showMessage(empty.title, subtitle: empty.subtitle)
            }
            return
        }
        top?.attach(to: list.template)
        list.show(leading + [CarPlayListSection(header: header, rows: rows)], ifEmpty: empty)
    }

    private func loadMore(_ done: @escaping () -> Void) {
        let limit = CarPlayPaging.nextPageLimit(
            loaded: items.count, maximumItemCount: capacity, pageSize: Self.pageSize)
        guard let fetch, limit > 0 else { return done() }
        guard !isLoading else {
            // A second tap while the next page loads still does nothing; only the first page's answer is waited for.
            guard isRefreshing else { return done() }
            moreAfterRefresh?()
            moreAfterRefresh = done
            return
        }
        isLoading = true
        let start = nextStart
        Task { [weak self] in
            defer { done() }
            do {
                let page = try await fetch(start, limit)
                guard let self else { return }
                self.isLoading = false
                self.items = Self.unique(self.join(self.items, page.items))
                self.nextStart = start + page.items.count
                // A server that runs out early ends the list here.
                self.total = page.items.isEmpty ? self.nextStart : page.total
                self.render()
            } catch {
                guard let self else { return }
                self.isLoading = false
                if !(error is CancellationError) {
                    self.context?.showFailure(String(localized: "Couldn't load more. Try again."))
                }
            }
        }
    }

    private func runMoreAfterRefresh() {
        isRefreshing = false
        guard let done = moreAfterRefresh else { return }
        moreAfterRefresh = nil
        loadMore(done)
    }

    private func continueInNewList(after shown: Int, _ done: @escaping () -> Void) {
        guard let context else { return done() }
        let next = CarPlayPagedList(
            title: title, context: context, base: base + shown, items: Array(items.dropFirst(shown)),
            nextStart: nextStart, total: total, header: header, empty: empty, fetch: fetch, join: join,
            makeRow: makeRow
        )
        if next.items.isEmpty { next.refresh() }
        context.push(next.list.template, owner: next, then: done)
    }

    private static func unique(_ items: [Item]) -> [Item] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0.id).inserted }
    }
}
