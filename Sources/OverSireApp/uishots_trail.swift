import Cocoa
import OverSireCore

// ─── --uishots: the item trail ───────────────────────────────────────────────
// trail:<scene> seeds a copy of OVERSIRE in memory only. The store on disk stays as it is.
// OVERSIRE-584 joins the shot epic. Its sub-items OVERSIRE-585 to 588 have no own epic.

extension UIShots {
    static let trailParent = "OVERSIRE-584"
    private static var trailBase: ProjectSnapshot?

    /// trail:sub (the second sub-item), first (‹ is off), last (› is off), own (a root item in an epic), plain (no epic, no parent),
    /// long (a long parent title, after resize:900x860), window (the item window) or work (Work › Items with a sub-item row).
    func trailState(_ scene: String, in w: AppWindow) {
        guard let current = projectStore.snapshot("OVERSIRE") else { print("UISHOTS trail: no OVERSIRE project"); return }
        let base = Self.trailBase ?? current
        Self.trailBase = base
        guard let parent = base.items.first(where: { $0.key == Self.trailParent }) else { print("UISHOTS trail: no \(Self.trailParent)"); return }
        let subs = base.subItemsByKey(of: parent.id)
        guard subs.count >= 3, base.epic(Self.epicID) != nil || current.epic(Self.epicID) != nil else {
            print("UISHOTS trail: needs 3 sub-items of \(Self.trailParent) and the shot epic"); return
        }
        let epics = current.epics ?? base.epics
        let long = "Parent review and worktree links for the item pages of every project on every Mac that the user owns"
        let items = base.items.map { i -> Item in
            var o = i
            if i.id == parent.id { o.epicId = Self.epicID } else if i.parentId == parent.id { o.epicId = nil; o.otherEpicIds = nil }
            guard scene == "long", i.id == parent.id, var json = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(o))) as? [String: Any] else { return o }
            json["title"] = long
            return (try? JSONSerialization.data(withJSONObject: json)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) } ?? o
        }
        projectStore.seed(ProjectSnapshot(summary: base.summary, statusOptions: base.statusOptions, items: items, fetchedAt: base.fetchedAt,
                                          fields: base.fields, me: base.me, meId: base.meId, index: base.index, intake: base.intake, epics: epics))

        switch scene {
        case "sub", "long": w.router.go(.item(subs[1].key, .overview))
        case "first": w.router.go(.item(subs[0].key, .overview))
        case "last": w.router.go(.item(subs[subs.count - 1].key, .overview))
        case "own": w.router.go(.item(parent.key, .overview))
        case "plain":
            let plain = base.rootItems.filter { $0.epicId == nil && $0.id != parent.id }.sorted { $0.key < $1.key }
            let loose = plain.first { i in !(base.index ?? []).contains { $0.parentId == i.id } } ?? plain.first
            guard let k = loose?.key else { print("UISHOTS trail: no item without an epic"); return }
            w.router.go(.item(k, .overview))
        case "window":
            ItemWindow.show(subs[1].id, store: projectStore)
            sessionWindow = ItemWindow.frontWindow
        case "work":
            FAVORITES.seed([subs[1].key])
            w.router.go(.work(.items))
        default: print("UISHOTS bad trail scene \(scene)")
        }
    }
}
