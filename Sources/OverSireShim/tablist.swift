import Foundation

// The order and the pins of the tabs, the Back list and the messages of a page.
// The shim and the iPhone and iPad app use this file.

/// Order, pins and selection. The pinned tabs are always first.
struct TabList: Equatable {
    struct Tab: Identifiable, Equatable {
        let id: Int
        /// The path of the page, with its query. The origin is that of the home.
        var page: String
        var title: String
        /// The part of the title that the strip does not cut, for example "Map".
        var view: String
        var pinned: Bool
    }

    private static let key = "pinnedTabs"

    private(set) var tabs: [Tab] = []
    private(set) var selected: Int?
    private var last = 0

    init() {}

    /// Only the pinned tabs come back.
    init(defaults: UserDefaults) {
        for saved in defaults.array(forKey: Self.key) as? [[String: String]] ?? [] {
            guard let page = saved["path"] else { continue }
            last += 1
            tabs.append(Tab(id: last, page: page, title: saved["title"] ?? "", view: "", pinned: true))
        }
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(tabs.filter(\.pinned).map { ["path": $0.page, "title": $0.title] }, forKey: Self.key)
    }

    subscript(id: Int) -> Tab? { tabs.first { $0.id == id } }

    private func index(_ id: Int) -> Int? { tabs.firstIndex { $0.id == id } }

    mutating func add(_ page: String) -> Int {
        last += 1
        tabs.append(Tab(id: last, page: page, title: "", view: "", pinned: false))
        selected = last
        return last
    }

    mutating func update(_ id: Int, page: String? = nil, title: String? = nil, view: String? = nil) {
        guard let i = index(id) else { return }
        var tab = tabs[i]
        tab.page = page ?? tab.page
        tab.title = title ?? tab.title
        tab.view = view ?? tab.view
        if tab != tabs[i] { tabs[i] = tab }
    }

    mutating func select(_ id: Int) {
        if index(id) != nil { selected = id }
    }

    /// The tab `by` places after the selected one. The ends join.
    mutating func step(_ by: Int) {
        guard let i = selected.flatMap(index) else { return }
        selected = tabs[((i + by) % tabs.count + tabs.count) % tabs.count].id
    }

    /// False for a pinned tab. The next tab gets the selection, else the one before.
    @discardableResult
    mutating func close(_ id: Int) -> Bool {
        guard let i = index(id), !tabs[i].pinned else { return false }
        tabs.remove(at: i)
        if selected == id { selected = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)].id }
        return true
    }

    /// Gives the closed tabs. The pinned tabs stay.
    mutating func closeOthers(_ id: Int) -> [Int] {
        guard index(id) != nil else { return [] }
        let closed = tabs.filter { !$0.pinned && $0.id != id }.map(\.id)
        tabs.removeAll { closed.contains($0.id) }
        if let selected, closed.contains(selected) { self.selected = id }
        return closed
    }

    /// The tab goes to the line between the pinned tabs and the others.
    mutating func pin(_ id: Int, _ on: Bool) {
        guard let i = index(id), tabs[i].pinned != on else { return }
        var tab = tabs.remove(at: i)
        tab.pinned = on
        tabs.insert(tab, at: tabs.count { $0.pinned })
    }

    /// A tab does not cross that line.
    func canMove(_ id: Int, by: Int) -> Bool {
        guard let i = index(id), tabs.indices.contains(i + by) else { return false }
        return tabs[i + by].pinned == tabs[i].pinned
    }

    mutating func move(_ id: Int, by: Int) {
        guard canMove(id, by: by), let i = index(id) else { return }
        tabs.insert(tabs.remove(at: i), at: i + by)
    }
}

/// The rows of the Back list.
enum BackList {
    /// Gives the places in `items` (oldest first), the nearest page first. Neighbors with one URL give one row:
    /// the steps inside an artifact make such neighbors.
    static func rows(_ items: [(url: URL, title: String)], current: URL?) -> [Int] {
        var rows: [Int] = []
        var last = current
        for i in items.indices.reversed() where items[i].url != last && rows.count < 10 {
            last = items[i].url
            rows.append(i)
        }
        return rows
    }
}

/// What a page tells the window through the handler `oversireTab`.
enum TabMessage: Equatable {
    case mark(view: String, icon: Data?, template: Bool)
    case open(URL)

    /// Only a `/ui/` page of the home can speak. A frame of an artifact can call the handler too.
    init?(_ body: Any, mainFrame: Bool, from url: URL?, home: Home?) {
        guard mainFrame, let url, let home, case .page = home.place(url), let body = body as? [String: Any] else { return nil }
        if let path = body["open"] as? String {
            guard let page = home.page(saved: path) else { return nil }
            self = .open(page)
        } else {
            guard let view = body["view"] as? String, view.count <= 100 else { return nil }
            let prefix = "data:image/png;base64,"
            let icon = (body["icon"] as? String).flatMap { $0.hasPrefix(prefix) ? Data(base64Encoded: String($0.dropFirst(prefix.count))) : nil }
            self = .mark(view: view, icon: icon.flatMap { $0.count <= 65_536 ? $0 : nil }, template: body["template"] as? Bool ?? false)
        }
    }
}
