import Cocoa
import OverSireCore

// The cells of an epic group row on the project list. They follow the columns of the item rows.
enum EpicGroupHeader {
    /// The lead as a name. Plane gives a user id: the member list turns it into a name. An id that is not known gives nil.
    static func leadName(_ epic: Epic, snap: ProjectSnapshot, store: ProjectStore) -> String? {
        guard let lead = epic.lead, !lead.isEmpty else { return nil }
        if let name = store.memberName(lead, projectKey: snap.summary.ref.storeKey) { return name }
        return lead.count == 36 && lead.filter({ $0 == "-" }).count == 4 ? nil : lead
    }

    /// The progress as "26/26", or "0" for an epic with no items.
    static func progress(_ r: EpicRollup) -> String { r.total == 0 ? "0" : "\(r.done)/\(r.total)" }

    /// `open` runs when the title is clicked.
    static func cells(_ r: EpicRollup, short: String, lead: String?, chevron: NSView, open: @escaping () -> Void) -> [String: NSView] {
        let late = r.lateDays != nil
        let id = NSTextField.text(short, size: 11.5, color: Palette.dim, mono: true)
        id.setAccessibilityElement(false)
        let key = NSStackView(h: [EpicGlyph(r.epic.state, late: late, size: 16), id], spacing: 6)
        let title = ActionButton(r.epic.title, style: .link, open)
        title.attributedTitle = NSAttributedString(string: r.epic.title, attributes: [
            .foregroundColor: Palette.fg, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
        title.truncates()
        title.alignment = .left
        title.setAccessibilityLabel("Open epic \(r.epic.title)")
        let count = NSTextField.text(progress(r), size: 11.5, color: Palette.dim, mono: true)
        count.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        var sub: [NSView] = []
        if r.total > 0 { sub.append(EpicBar(done: r.done, started: r.started, total: r.total).fixedWidth(44)) }
        sub.append(count)
        let state = r.epic.state.isClosed ? EpicColor.word(r.epic.state) : EpicBoard.due(r)
        let status = NSTextField.text(state, size: 12, weight: late ? .semibold : .regular, color: late ? Palette.bad : Palette.dim)
        return ["status": chevron, "key": key, "title": title, "sub": NSStackView(h: sub, spacing: 6), "session": status,
                "who": lead.map { Avatar($0) as NSView } ?? Spacer(20)]
    }

    static func noEpicCells(_ title: String, count: Int, chevron: NSView) -> [String: NSView] {
        let name = NSStackView(h: [NSTextField.text(title, size: 13, weight: .semibold), NSTextField.text("\(count)", size: 12, color: Palette.dim)], spacing: 8)
        return ["status": chevron, "key": Glyph("circle.dashed", color: Palette.dim, size: 13), "title": name]
    }
}
