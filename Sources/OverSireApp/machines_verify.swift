import Cocoa
import OverSireCore

// ─── Settings › Machines › Verify ────────────────────────────────────────────
// The order of the machines for Verify runs, the slots of each machine and the next target.

extension MachinesModel {
    /// The Verify card: the place, the machine order and the next target.
    struct VerifySection: Equatable {
        enum Skip: Equatable { case offline, takesNoRuns, full }

        struct SkipRow: Equatable {
            var machine: String
            var why: Skip

            var text: String {
                switch why {
                case .offline: return "\(machine) is offline"
                case .takesNoRuns: return "\(machine) takes no runs"
                case .full: return "\(machine) is full"
                }
            }
        }

        /// A machine where the hooks do not send the tests to Verify.
        struct HookWarning: Equatable {
            var machine: String
            var harness: String
            var text: String
        }

        struct Row: Equatable {
            var rank: Int
            var machine: String
            var isThis: Bool
            /// The machine that asks: it takes its own runs.
            var isAsker: Bool
            var online: Bool
            /// nil: the machine gave no answer (offline, or an old daemon).
            var slots: Int?
            var busy: Int
            var free: Int
            /// nil: not known.
            var takeRemote: Bool?
            var next: Bool
            var loadText: String
            var canMoveUp: Bool
            var canMoveDown: Bool

            /// The load is known: the machine is online and gave its slots.
            var hasLoad: Bool { online && slots != nil }

            /// "2 of 4 busy · 2 free", "Full", or why the machine has no load.
            static func loadText(online: Bool, slots: Int?, busy: Int, free: Int, known: Bool) -> String {
                guard online else { return "Offline · skipped" }
                guard let slots else { return "Update oversire to see this." }
                guard known else { return "Load not known" }
                return free == 0 ? "Full" : "\(busy) of \(slots) busy · \(free) free"
            }

            /// "–": the machine gave no answer.
            var takeText: String { takeRemote.map { $0 ? "On" : "Off" } ?? "–" }

            var label: String {
                var parts = ["\(rank)", machine + (isThis ? ", this Mac" : ""), loadText]
                if let slots { parts.append("\(slots) slots") }
                if let t = takeRemote { parts.append("takes runs from other machines \(t ? "on" : "off")") }
                if next { parts.append("gets the next run") }
                return parts.joined(separator: ", ")
            }
        }

        var place: VerifyPlace
        var rows: [Row]
        /// The machine that gets the next run. nil: all are full, or the place is No runs.
        var next: String?
        var skipped: [SkipRow]
        var allFull: Bool
        /// The machine that asks: this Mac, else (a client Mac) the Run sessions on machine, else home.
        var asker: String
        var askerIsThis: Bool
        /// The home keeps the order and answers. False: the controls are off.
        var editable: Bool
        var lockNote: String?
        /// The home that keeps the placement. nil: not known.
        var home: String?
        var hookWarnings: [HookWarning]

        var nextLead: String {
            let who = askerIsThis ? "\(asker) (this Mac)" : asker
            if place == .none { return "Each run stays on \(who)." }
            if allFull { return "All machines are full. The run waits on \(asker)." }
            return "Next run from \(who):"
        }

        /// The name of the target, for the bold part of the line.
        var nextTarget: String? {
            guard place != .none, let n = next else { return nil }
            return rows.first { $0.machine == n }?.isThis == true ? "\(n) (this Mac)" : n
        }

        var nextText: String { [nextLead, nextTarget].compactMap { $0 }.joined(separator: " ") }

        /// The second line: the skipped machines and the free slots.
        var detail: String {
            if place == .none { return "Send runs to other machines is set to No runs." }
            var parts: [String] = []
            if !skipped.isEmpty { parts.append("Skipped: " + skipped.map(\.text).joined(separator: ", ") + ".") }
            if let n = next, let r = rows.first(where: { $0.machine == n }), let slots = r.slots {
                parts.append("\(r.free) of \(slots) slots free.")
            }
            if allFull { parts.append("No machine has a free slot.") }
            return parts.joined(separator: " ")
        }

        var headerNote: String { home.map { "Shared by all machines. Home (\($0)) keeps it." } ?? "Shared by all machines. Home keeps it." }

        static let ruleNote = "A run goes to the first machine in this order that is online, has a free slot and has the toolchains of the repo. "
            + "A machine with Take runs off gets only its own runs. When all machines are full, the run waits on the machine that asked. "
            + "A build command stays on the machine that asked. A run with linked repos goes to another machine only when each link "
            + "is a git repo with an origin, at most two folders above the repo."

        /// nil: no machine gave its Verify settings.
        init?(_ s: MachinesSnapshot, machines: [Machine]) {
            let this = machines.first(where: \.isThis)
            guard !s.verify.isEmpty, let asker = (this ?? machines.first(where: \.runsSessions) ?? machines.first(where: \.home))?.name else { return nil }
            let placement = s.placement
            place = placement?.place ?? .heavy
            self.asker = asker
            askerIsThis = this != nil
            let names = MachinesModel.verifyOrder(order: placement?.order ?? [], machines: machines, loads: s.loads, this: asker)
            let byName = Dictionary(machines.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            let homeMachine = machines.first(where: \.home)
            home = s.placementHome ?? homeMachine?.name
            editable = placement != nil && homeMachine?.online != false
            if editable {
                lockNote = nil
            } else if let h = homeMachine, !h.online {
                lockNote = "\(h.name) is offline. Change the order when it is back."
            } else {
                lockNote = "Update oversire on \(homeMachine?.name ?? "the home machine") to set the order."
            }
            var rows: [Row] = names.enumerated().compactMap { i, n in
                guard let m = byName[n] else { return nil }
                let settings = s.verify[n]
                let load = s.loads[n]
                let slots = settings?.slots ?? load?.slots
                let used = (load?.running ?? 0) + (load?.queued ?? 0)
                let busy = min(slots ?? 0, used)
                let free = max(0, (slots ?? 0) - used)
                return Row(rank: i + 1, machine: n, isThis: m.isThis, isAsker: n == asker, online: m.online, slots: slots, busy: busy, free: free,
                           takeRemote: settings?.takeRemote ?? load?.takeRemote, next: false,
                           loadText: Row.loadText(online: m.online, slots: slots, busy: busy, free: free, known: load != nil),
                           canMoveUp: i > 0, canMoveDown: i < names.count - 1)
            }
            let target = place == .none ? (machine: nil, skipped: []) : MachinesModel.nextTarget(rows: rows)
            next = target.machine
            skipped = target.skipped
            allFull = place != .none && target.machine == nil
            for i in rows.indices { rows[i].next = rows[i].machine == target.machine }
            self.rows = rows
            hookWarnings = Self.hookWarnings(s, machines: rows.compactMap { byName[$0.machine] })
        }

        /// One warning for each online machine and harness with hooks that do not run the gate. In the order of `machines`.
        static func hookWarnings(_ s: MachinesSnapshot, machines: [Machine]) -> [HookWarning] {
            machines.filter(\.online).flatMap { m in
                (s.harnesses[m.name] ?? []).compactMap { h -> HookWarning? in
                    let title = MachinesModel.hook(h).title
                    let text: String
                    if h.problem == .exeMissing {
                        text = "\(m.name): the \(title) hooks call a missing binary. The Verify gate does not run. Run oversire hooks install on \(m.name)."
                    } else if h.problem == .stale {
                        text = "\(m.name): no \(title) hook call for 15 min while sessions ran. The Verify gate does not run. Run oversire hooks status on \(m.name)."
                    } else if h.problem == nil && h.hooks == .outdated {
                        text = "\(m.name): the \(title) hooks are old. Run oversire hooks install on \(m.name)."
                    } else {
                        return nil
                    }
                    return HookWarning(machine: m.name, harness: h.name, text: text)
                }
            }
        }
    }

    /// The machines in the order that a run follows (OVERSIRE-703). The listed machines come first, as listed.
    /// The unlisted machines follow, by free slots and then name. This Mac goes last when it is not listed.
    static func verifyOrder(order: [String], machines: [Machine], loads: [String: VerifyLoad], this: String) -> [String] {
        let names = machines.map(\.name)
        var seen = Set<String>()
        let listed = order.filter { names.contains($0) && seen.insert($0).inserted }
        func free(_ n: String) -> Int { loads[n].map { max(0, $0.slots - $0.running - $0.queued) } ?? 0 }
        let rest = names.filter { !seen.contains($0) && $0 != this }
            .sorted { free($0) != free($1) ? free($0) > free($1) : $0 < $1 }
        return listed + rest + (names.contains(this) && !seen.contains(this) ? [this] : [])
    }

    /// The first machine that is online, takes runs (or is the asker) and has a free slot, and the machines it skips.
    /// The asker is last when it is not listed, so it is the fallback.
    static func nextTarget(rows: [VerifySection.Row]) -> (machine: String?, skipped: [VerifySection.SkipRow]) {
        var skipped: [VerifySection.SkipRow] = []
        for r in rows {
            if !r.online { skipped.append(.init(machine: r.machine, why: .offline)) }
            else if !r.isAsker && r.takeRemote != true { skipped.append(.init(machine: r.machine, why: .takesNoRuns)) }
            else if r.free <= 0 { skipped.append(.init(machine: r.machine, why: .full)) }
            else { return (r.machine, skipped) }
        }
        return (nil, skipped)
    }
}

extension VerifyPlace {
    var title: String {
        switch self {
        case .heavy: return "Heavy runs"
        case .all: return "All runs"
        case .none: return "No runs"
        }
    }

    var note: String {
        switch self {
        case .heavy: return "Heavy runs take 60 s or more: the median of the last 10 passes of the repo. Other runs stay on the machine that asked."
        case .all: return "Each test run follows the machine order below, short runs too."
        case .none: return "Each run stays on the machine that asked."
        }
    }
}

// MARK: Views

/// One square for each slot. A filled square is a busy slot. An empty square is a free slot.
final class SlotSquares: NSView {
    static let side: CGFloat = 10
    static let gap: CGFloat = 3
    static let most = 16

    let busy: Int
    let total: Int

    init(busy: Int, total: Int) {
        self.busy = busy
        self.total = min(total, Self.most)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("\(busy) of \(total) busy")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: max(1, CGFloat(total) * (Self.side + Self.gap) - Self.gap), height: Self.side)
    }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for i in 0..<total {
                let r = NSRect(x: CGFloat(i) * (Self.side + Self.gap), y: 0, width: Self.side, height: Self.side)
                if i < busy {
                    Palette.warn.setFill()
                    NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2).fill()
                } else {
                    let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: 1.5, yRadius: 1.5)
                    p.lineWidth = 1.5
                    Palette.dim.setStroke()
                    p.stroke()
                }
            }
        }
    }
}

extension SettingsPage {
    private static let verifyCols: (rank: CGFloat, load: CGFloat, slots: CGFloat, take: CGFloat, order: CGFloat) = (24, 190, 64, 84, 56)
    private static var verifyFlipKey = 0

    func machineVerify(_ b: NSStackView, _ m: MachinesModel) {
        guard let v = m.verify else { return }
        let c = MachinesController.shared
        c.pageOpen = { [weak self] in self?.isShown == true && self?.view.window != nil }
        let off = offlineLink.map { $0.refusal($0.homeName ?? data.clientName) ?? "" }
        let card = ListCard()

        let pop = PopUp(VerifyPlace.allCases.map(\.title), selected: VerifyPlace.allCases.firstIndex(of: v.place) ?? 0,
                        label: "Send runs to other machines") { i in c.setPlace(VerifyPlace.allCases[i]) }
        if !v.editable { pop.lock(v.lockNote ?? "") } else if let off { pop.lock(off) }
        card.add(Row([TwoLine("Send runs to other machines", subView: NSTextField.text(v.place.note, size: 11.5, color: Palette.dim, lines: 2)), Spacer(), pop], height: 62, label: "Send runs to other machines"))
        card.add(verifyNext(v))
        for w in v.hookWarnings { card.add(verifyHookWarning(w)) }
        card.add(verifyHead())
        for r in v.rows { card.add(verifyRow(r, v, off: off)) }

        let title = NSTextField.text(v.headerNote, size: 11.5, color: Palette.dim)
        let col = NSStackView(v: [SectionTitle(SettingsAnchor.verify.title, action: title)], spacing: 6)
        col.addFull(card)
        if let n = v.lockNote {
            col.addFull(NSStackView(h: [Glyph("info.circle", color: Palette.dim, size: 12),
                                        NSTextField.text(n, size: 11.5, color: Palette.dim, lines: 2)], spacing: 5))
        }
        col.addFull(NSTextField.text(MachinesModel.VerifySection.ruleNote, size: 11.5, color: Palette.dim, lines: 5))
        col.identifier = SettingsAnchor.verify.id
        b.addFull(col)
    }

    /// The live line: where the next run goes. Amber with a warning symbol when all machines are full.
    private func verifyNext(_ v: MachinesModel.VerifySection) -> NSView {
        let tone: Tone
        if v.place == .none { tone = Tone(symbol: "minus.circle", color: Palette.dim, word: "Runs stay here") }
        else if v.allFull { tone = Tone(symbol: "exclamationmark.triangle.fill", color: Palette.warn, word: "All machines are full") }
        else { tone = Tone(symbol: "arrow.right.circle.fill", color: Palette.acc, word: "Next run") }
        let head = NSTextField.text("", size: 13)
        let text = NSMutableAttributedString(string: v.nextLead, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Palette.mut])
        if let t = v.nextTarget {
            text.append(NSAttributedString(string: " " + t, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: Palette.fg]))
        }
        head.attributedStringValue = text
        let detail = NSTextField.text(v.detail, size: 11.5, color: Palette.dim)
        detail.toolTip = v.detail
        let col = NSStackView(v: [head, detail], spacing: 2)
        col.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = Row([Glyph(tone, size: 16), col, Spacer()], height: 52, label: "\(v.nextText) \(v.detail)")
        row.setAccessibilityRole(.staticText)
        if v.allFull { row.restFill = Palette.warn.withAlphaComponent(0.14) }
        return row
    }

    /// A machine where the Verify gate does not run. A symbol and the word Warning, not only the color.
    private func verifyHookWarning(_ w: MachinesModel.VerifySection.HookWarning) -> NSView {
        let text = NSTextField.text(w.text, size: 12, color: Palette.fg, lines: 2)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        text.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let row = Row([Glyph("exclamationmark.triangle.fill", color: Palette.warn, size: 14, label: "Warning"), text], height: 48, label: "Warning: \(w.text)")
        row.setAccessibilityRole(.staticText)
        row.restFill = Palette.warn.withAlphaComponent(0.14)
        return row
    }

    private func verifyHead() -> NSView {
        let k = Self.verifyCols
        func head(_ s: String, _ w: CGFloat? = nil) -> NSView {
            let t = NSTextField.text(s.uppercased(), size: 10.5, weight: .semibold, color: Palette.dim)
            if let w { t.widthAnchor.constraint(equalToConstant: w).isActive = true }
            return t
        }
        let row = Row([head("#", k.rank), head("Machine"), Spacer(), head("Load", k.load), head("Slots", k.slots), head("Take runs", k.take),
                       head("Order", k.order)], height: 28, label: "Columns: machine, load, slots, take runs, order")
        return row
    }

    private func verifyRow(_ r: MachinesModel.VerifySection.Row, _ v: MachinesModel.VerifySection, off: String?) -> NSView {
        let c = MachinesController.shared
        let k = Self.verifyCols
        func fixed(_ view: NSView, _ w: CGFloat) -> NSView {
            view.widthAnchor.constraint(equalToConstant: w).isActive = true
            return view
        }

        let rank = Box(fill: Palette.sel, border: nil, radius: 12)
        let n = NSTextField.text("\(r.rank)", size: 12, weight: .bold)
        n.alignment = .center
        rank.addSubview(n)
        NSLayoutConstraint.activate([
            rank.widthAnchor.constraint(equalToConstant: k.rank), rank.heightAnchor.constraint(equalToConstant: k.rank),
            n.centerXAnchor.constraint(equalTo: rank.centerXAnchor), n.centerYAnchor.constraint(equalTo: rank.centerYAnchor),
        ])

        var names: [NSView] = [NSTextField.text(r.machine, size: 13, weight: .medium)]
        if r.isThis { names.append(NSTextField.text("this Mac", size: 11.5, color: Palette.dim)) }
        var nameCol: [NSView] = [NSStackView(h: names, spacing: 6)]
        if r.next { nameCol.append(Chiplet("Gets the next run", symbol: "arrow.right", color: Palette.acc, fill: Palette.acc.withAlphaComponent(0.14))) }
        let name = NSStackView(v: nameCol, spacing: 4)
        name.setContentHuggingPriority(.init(1), for: .horizontal)

        let full = r.hasLoad && r.free == 0
        var load: [NSView] = []
        if let slots = r.slots { load.append(SlotSquares(busy: r.online ? r.busy : 0, total: slots)) }
        let loadText = NSTextField.text(r.loadText, size: 12, weight: full ? .semibold : .regular, color: full ? Palette.warn : r.online ? Palette.mut : Palette.dim)
        load.append(loadText)
        let loadCol = NSStackView(v: load, spacing: 4)

        let title = "Test slots on \(r.machine)"
        let slotsPop: PopUp
        if let slots = r.slots {
            // A count above the list stays shown as its own item.
            let counts = (Self.slotChoices + (Self.slotChoices.contains(slots) ? [] : [slots])).sorted()
            slotsPop = PopUp(counts.map(String.init), selected: counts.firstIndex(of: slots) ?? 0, label: title) { i in
                if i < counts.count { c.setTestSlots(r.machine, counts[i]) }
            }
            slotsPop.toolTip = Self.testSlotsNote
        } else {
            slotsPop = PopUp(["–"], selected: 0, label: title) { _ in }
            slotsPop.isEnabled = false
        }

        let sw = NSSwitch()
        sw.state = r.takeRemote == true ? .on : .off
        sw.controlSize = .small
        sw.setAccessibilityLabel("Take runs from other machines on \(r.machine)")
        let flip = ClosureTarget { [weak sw] in c.setTakeRemote(r.machine, sw?.state == .on) }
        sw.target = flip
        sw.action = #selector(ClosureTarget.fire)
        objc_setAssociatedObject(sw, &Self.verifyFlipKey, flip, .OBJC_ASSOCIATION_RETAIN)
        sw.isEnabled = r.slots != nil
        let take = NSStackView(h: [sw, NSTextField.text(r.takeText, size: 12, color: Palette.dim)], spacing: 6)

        let up = IconButton("chevron.up", label: "Move \(r.machine) up", tip: "Move up") { c.move(r.machine, by: -1) }
        let down = IconButton("chevron.down", label: "Move \(r.machine) down", tip: "Move down") { c.move(r.machine, by: 1) }
        up.isEnabled = v.editable && r.canMoveUp
        down.isEnabled = v.editable && r.canMoveDown
        for b in [up, down] { b.alphaValue = b.isEnabled ? 1 : 0.35 }

        if let off {
            for x: NSView in [slotsPop, sw, up, down] { x.lock(off) }
        } else if !v.editable {
            for x: NSView in [up, down] { x.lock(v.lockNote ?? "") }
        }

        let row = Row([rank, name, Spacer(), fixed(loadCol, k.load), fixed(slotsPop, k.slots), fixed(take, k.take),
                       fixed(NSStackView(h: [up, down], spacing: 4), k.order)], height: 58, label: r.label)
        if r.next { row.restFill = Palette.acc.withAlphaComponent(0.12) }
        return row
    }
}
