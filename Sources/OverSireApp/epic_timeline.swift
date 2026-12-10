import Foundation
import OverSireCore

/// The lines of the epic Timeline: the epic rows, and with `.items` the rows of its items and their sub-items.
struct EpicTimeline {
    enum Scope: String, CaseIterable {
        case epic, items

        var label: String { self == .epic ? "Epic only" : "Items and below" }
    }

    struct Line: Hashable {
        let id: String
        let at: Date
        let item: String?
        /// A sub-item: a key that is not a member and not the epic.
        let indent: Bool
        let kind: Event.Kind
        let text: String
        let who: String?
    }

    private static let shownKeys = 8

    /// Newest first. Adds and removes of the epic in the same minute fold into one line. An add and a remove of one key cancel.
    static func lines(epicKey: String, epicRows: [Event], memberRows: [Event], members: Set<String>, scope: Scope, limit: Int = 300) -> [Line] {
        let epic = epicKey.uppercased()
        let members = Set(members.map { $0.uppercased() })
        let rows = ItemJournal.merge(epicRows, scope == .items ? memberRows : []).filter { $0.kind != .itemViewed }
        func ofEpic(_ e: Event) -> Bool { e.parentItem?.uppercased() == epic }
        func line(_ e: Event) -> Line {
            let key = e.item?.uppercased()
            return Line(id: e.id, at: e.at, item: e.item, indent: key.map { $0 != epic && !members.contains($0) } ?? false, kind: e.kind,
                        text: e.headline, who: who(e))
        }

        var out: [Line] = []
        var folds: [Int: [Event]] = [:]
        for e in rows {
            if (e.kind == .epicItemAdded || e.kind == .epicItemRemoved), ofEpic(e) {
                folds[Int(floor(e.at.timeIntervalSince1970 / 60)), default: []].append(e)
            } else {
                out.append(line(e))
            }
        }
        for bucket in folds.values {
            var added = bucket.filter { $0.kind == .epicItemAdded }, removed = bucket.filter { $0.kind == .epicItemRemoved }
            let both = Set(added.compactMap { $0.item?.uppercased() }).intersection(removed.compactMap { $0.item?.uppercased() })
            added.removeAll { both.contains($0.item?.uppercased() ?? "") }
            removed.removeAll { both.contains($0.item?.uppercased() ?? "") }
            for group in [added, removed] where !group.isEmpty {
                if group.count == 1 { out.append(line(group[0])); continue }
                out.append(fold(group, epicKey: epicKey))
            }
        }
        out.sort { ($0.at, $0.id) > ($1.at, $1.id) }
        return Array(out.prefix(limit))
    }

    private static func who(_ e: Event) -> String? { e.actor.isEmpty ? nil : e.actor }

    /// "Added 5 items: SLING-687, 689, 183". A key drops the prefix of the first key when it has the same one.
    private static func fold(_ group: [Event], epicKey: String) -> Line {
        let sorted = group.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        let keys = sorted.compactMap(\.item)
        let head = keys.first.flatMap { k in k.lastIndex(of: "-").map { String(k[..<$0]) } } ?? ""
        let shown = keys.prefix(shownKeys).enumerated().map { n, k in
            n > 0 && !head.isEmpty && k.hasPrefix(head + "-") ? String(k.dropFirst(head.count + 1)) : k
        }
        let more = keys.count > shownKeys ? " and \(keys.count - shownKeys) more" : ""
        let verb = sorted[0].kind == .epicItemAdded ? "Added" : "Removed"
        let actors = Set(sorted.map(\.actor))
        return Line(id: "fold:\(sorted[0].id)", at: sorted.last?.at ?? sorted[0].at, item: epicKey, indent: false, kind: sorted[0].kind,
                    text: "\(verb) \(keys.count) items: \(shown.joined(separator: ", "))\(more)",
                    who: actors.count == 1 ? who(sorted[0]) : nil)
    }

    // MARK: Scope

    private static func defaultsKey(_ epicKey: String) -> String { "epicTimelineScope.\(epicKey.uppercased())" }

    /// Items and below, until you pick another scope for this epic.
    static func scope(for epicKey: String, defaults: UserDefaults = .standard) -> Scope {
        defaults.string(forKey: defaultsKey(epicKey)).flatMap(Scope.init(rawValue:)) ?? .items
    }

    static func setScope(_ s: Scope, for epicKey: String, defaults: UserDefaults = .standard) {
        defaults.set(s.rawValue, forKey: defaultsKey(epicKey))
    }
}
