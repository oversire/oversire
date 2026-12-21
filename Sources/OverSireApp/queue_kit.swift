import Cocoa
import OverSireCore

// ─── Queue kit ───────────────────────────────────────────────────────────────
// The small views of the queue pages (OVERSIRE-1095): Work › Queues and Plan › Queue of a project.

// One block for each slot: filled while a session runs in it. The text next to it gives the count.
final class SlotMeter: NSStackView {
    init(busy: Int, slots: Int) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 3
        translatesAutoresizingMaskIntoConstraints = false
        for i in 0..<max(busy, slots) {
            let b = Box(fill: i < busy ? (i < slots ? Palette.run : Palette.bad) : nil, border: i < busy ? nil : Palette.line, radius: 2)
            b.widthAnchor.constraint(equalToConstant: 12).isActive = true
            b.heightAnchor.constraint(equalToConstant: 8).isActive = true
            addArrangedSubview(b)
        }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
}

// The steps of a run as small boxes, then "4/6 · Implement". Done steps are filled, the current step is ringed.
final class RunStepBar: NSStackView {
    init(_ r: RunbookRun) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        let at = r.position.map { $0 - 1 } ?? r.runbook.steps.count
        let boxes = NSStackView(h: r.runbook.steps.indices.map { i -> NSView in
            let b = Box(fill: i < at ? Palette.ok : nil, border: i == at ? Palette.run : i < at ? nil : Palette.line, radius: 2)
            if i == at { b.borderWidth = 2 }
            b.widthAnchor.constraint(equalToConstant: 8).isActive = true
            b.heightAnchor.constraint(equalToConstant: 8).isActive = true
            return b
        }, spacing: 2)
        let name = r.current.flatMap { r.runbook.step($0)?.name } ?? ""
        let text = "\(min(at + 1, r.runbook.steps.count))/\(r.runbook.steps.count)" + (name.isEmpty ? "" : " · " + name)
        let label = NSTextField.text(text, size: 11.5, color: Palette.mut)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        addArrangedSubview(boxes)
        addArrangedSubview(label)
        setAccessibilityElement(true)
        setAccessibilityLabel("\(r.runbook.name): step \(text)")
    }
    required init?(coder: NSCoder) { fatalError() }
}

// An empty slot in the Running column.
// `left` names the session that freed it.
final class FreeSlot: Box {
    init(_ left: String? = nil) {
        super.init(fill: nil, border: Palette.line, radius: 8)
        let text = "Free slot" + (left.map { "\n" + $0 } ?? "")
        let t = NSTextField.text(text, size: 12, color: Palette.dim, lines: 3)
        t.alignment = .center
        addSubview(t)
        t.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([t.centerXAnchor.constraint(equalTo: centerXAnchor), t.centerYAnchor.constraint(equalTo: centerYAnchor),
                                     t.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
                                     heightAnchor.constraint(equalTo: t.heightAnchor, constant: left == nil ? 28 : 16)])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text.replacingOccurrences(of: "\n", with: ", "))
    }
    required init?(coder: NSCoder) { fatalError() }
}

// A work order that the hub holds (cloud): the key, the title, and why the hub holds it.
final class HeldRow: Row {
    init(key: String, title: String?, note: String, open: @escaping () -> Void) {
        let k = NSTextField.text(key, size: 12, mono: true)
        k.setContentCompressionResistancePriority(.required, for: .horizontal)
        var views: [NSView] = [Glyph("pause.circle", color: Palette.warn, size: 11).fixedWidth(22), k]
        if let title {
            let t = NSTextField.text(title, size: 12.5)
            t.lineBreakMode = .byTruncatingTail
            t.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            t.setContentHuggingPriority(.init(1), for: .horizontal)
            views.append(t)
        }
        super.init(views + [Spacer(), Chiplet(note, color: Palette.warn)], height: 32, inset: 6, label: "\(key) held: \(note)", onClick: open)
    }
    required init?(coder: NSCoder) { fatalError() }
}

// "Add to queue" asks how the item starts: a runbook, the project default checked, or one session.
struct QueueAddMenu {
    let data: AppData

    func choices(_ key: String, done: @escaping () -> Void = {}) -> [NSMenuItem] {
        let project = key.split(separator: "-").first.map(String.init) ?? key
        let def = PROJECTS_CFG.runbook(for: project)?.id
        let data = data
        func add(_ id: String?) {
            var args: [String: JSONValue] = ["key": .string(key)]
            if let id { args["runbook"] = .string(id) }
            data.actions.run("queue.add", args) { _ in done() }
        }
        let books = PROJECTS_CFG.runtime.runbooks.map { b in
            let a = ClosureItem("Run \(b.name)" + (b.id == def ? " (default)" : "")) { add(b.id) }
            a.state = b.id == def ? .on : .off
            return a
        }
        return books + [ClosureItem("One session") { add(nil) }]
    }

    func show(_ key: String, at anchor: NSView, done: @escaping () -> Void) {
        let list = choices(key, done: done)
        let m = NSMenu()
        list.forEach { m.addItem($0) }
        withExtendedLifetime(list) { m.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 3), in: anchor) }
    }
}
