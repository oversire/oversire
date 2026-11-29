import Foundation
import OverSireCore

/// The path to an item: project, epic, parent and the item itself. A part that does not exist is left out.
struct ItemTrail: Hashable {
    enum Part: Hashable {
        case project(identifier: String, title: String)
        case epic(project: String, id: EpicID, title: String, shortID: String)
        case parent(key: String, title: String?)
        case current(key: String)
    }

    /// The place of a sub-item among the loaded sub-items of its parent.
    struct Siblings: Hashable {
        let index: Int
        let count: Int
        let previous: String?
        let next: String?
    }

    let parts: [Part]
    let siblings: Siblings?

    /// "oversire › Parent review and worktree links › OVERSIRE-584". No current key.
    var subtitle: String {
        parts.compactMap { part -> String? in
            switch part {
            case .project(_, let title): return title
            case .epic(_, _, let title, _): return title
            case .parent(let key, _): return key
            case .current: return nil
            }
        }.joined(separator: " › ")
    }

    static func build(snap: ProjectSnapshot, item: Item, shortIDs: EpicShortIDs) -> ItemTrail {
        let ident = snap.summary.identifier
        var parts: [Part] = [.project(identifier: ident, title: snap.summary.title)]
        if let src = snap.epicSource(of: item.id), let e = snap.epic(src.epicId) {
            parts.append(.epic(project: ident, id: e.id, title: e.title, shortID: shortIDs[e]))
        }
        var siblings: Siblings?
        if let pid = item.parentId {
            let loaded = snap.items.first { $0.id == pid }
            if let key = snap.key(of: pid) { parts.append(.parent(key: key, title: loaded?.title)) }
            let all = snap.subItemsByKey(of: pid)
            if let i = all.firstIndex(where: { $0.id == item.id }) {
                siblings = Siblings(index: i + 1, count: all.count, previous: i > 0 ? all[i - 1].key : nil,
                                    next: i + 1 < all.count ? all[i + 1].key : nil)
            }
        }
        parts.append(.current(key: item.key))
        return ItemTrail(parts: parts, siblings: siblings)
    }
}
