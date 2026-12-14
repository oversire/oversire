import Cocoa
import OverSireCore

// The card "Rate cards" of the Prices tab (OVERSIRE-902): the cards as pills, the rows of one card on one day, and the edits.
// Each edit sends the whole card to home with the `updatedAt` of the card that the app read. Home refuses a stale card (409).
final class RateCardsView: Card {
    private let page: PricesPage
    private let env: PricesEnv
    private let view: RateCardView
    private let day: String
    private let message = NSStackView(v: [], spacing: 0)
    private var focusField: NSView?

    static let shares: [CGFloat] = [0.22, 0.14, 0.14, 0.16, 0.16, 0.18]

    init(page: PricesPage, env: PricesEnv) {
        self.page = page
        self.env = env
        let id = PricesState.card.flatMap { c in page.cards.contains { $0.card.id == c } ? c : nil } ?? page.cards.first?.card.id ?? RateCard.builtInID
        PricesState.card = id
        let shown = page.cards.first { $0.card.id == id } ?? page.cards[0]
        view = shown
        let wanted = PricesState.days[id]
        day = wanted.flatMap { shown.card.days.contains($0) ? $0 : nil } ?? shown.card.shownDay(today: env.today()) ?? env.today()
        super.init(padding: 12, spacing: 10)
        setAccessibilityLabel("Rate cards")
        identifier = NSUserInterfaceItemIdentifier("prices-rate-cards")
        add(pills())
        add(dayLine())
        add(table())
        add(buttons())
        if !page.unpriced.isEmpty {
            add(UnpricedBanner(models: page.unpriced) { [weak self] in self?.addPending(model: $0) })
        }
        add(message)
        showMessage(PricesState.cardMessage)
        add(NSTextField.text(Self.footnote(view), size: 11.5, color: Palette.mut, lines: 6))
    }
    required init?(coder: NSCoder) { fatalError() }

    private var card: RateCard { view.card }

    static func footnote(_ v: RateCardView) -> String {
        var s = ""
        if let d = v.card.discountPct, d > 0 { s += "This card takes \(CostFormat.rate(d).replacingOccurrences(of: ".00", with: ""))% off all its models. " }
        s += "A card can also set a discount for all its models. An agent does not have a price of its own: its model picks the row on the card of its account, "
            + "and the Agents tab shows that price. The CLI does the same: oversire agent prices set and oversire agent account price."
        return s
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard PricesState.focusPending, let f = focusField, window != nil else { return }
        PricesState.focusPending = false
        DispatchQueue.main.async { [weak f] in f?.window?.makeFirstResponder(f) }
    }

    // MARK: Parts

    private func pills() -> NSView {
        var items: [NSView] = [NSTextField.text("Rate cards", size: 13, weight: .semibold)]
        for c in page.cards {
            var name = c.card.name
            if c.builtIn { name += " · reference" }
            if c.edited { name += " · edited" }
            let on = c.card.id == card.id
            let t = NSTextField.text(name, size: 11.5, weight: on ? .semibold : .regular, color: on ? Palette.acc : Palette.fg)
            let r = Row([t], height: 20, inset: 9, label: "Rate card \(c.card.name)" + (on ? ", shown" : "")) { [weak self] in
                PricesState.card = c.card.id
                PricesState.pending = nil
                PricesState.cardMessage = nil
                self?.env.changed()
            }
            r.radius = 12
            r.restBorder = on ? Palette.acc : Palette.line
            r.selected = on
            items.append(r)
        }
        let new = Row([NSTextField.text("+ New card", size: 11.5, color: Palette.acc)], height: 20, inset: 9, label: "New rate card") { [weak self] in self?.newCard() }
        new.radius = 12
        new.restBorder = Palette.line
        items.append(new)
        return Wrap(items)
    }

    private func dayLine() -> NSView {
        let days = card.days
        let titles = days.isEmpty ? ["No rates yet"] : days.map(CostFormat.day)
        let pop = PopUp(titles, selected: days.firstIndex(of: day) ?? 0, label: "Valid from, rates of \(card.name)") { [weak self] i in
            guard let self, days.indices.contains(i) else { return }
            PricesState.days[self.card.id] = days[i]
            PricesState.pending = nil
            self.env.changed()
        }
        pop.isEnabled = !days.isEmpty
        return NSStackView(h: [NSTextField.text("USD for each 1M tokens", size: 12, color: Palette.mut), Spacer(),
                               NSTextField.text("Valid from", size: 12, color: Palette.mut), pop], spacing: 8)
    }

    private func table() -> NSView {
        let t = ColumnTable(shares: Self.shares, gap: 6, inset: 4)
        t.head(["Model"] + RateField.allCases.map(\.title), right: [1, 2, 3, 4, 5])
        for (index, row) in card.rows(on: day) {
            var cells: [NSView] = [modelCell(row)]
            for f in RateField.allCases {
                let n = NumberField(CostFormat.rate(f.value(row)), label: f.label(model: row.model, date: day))
                n.onCommit = { [weak self] text in self?.edit(f, model: row.model, text: text) }
                cells.append(n)
            }
            t.add(line(cells), cells: cells)
            _ = index
        }
        if let p = PricesState.pending { pendingLine(p, in: t) }
        if card.rows(on: day).isEmpty, PricesState.pending == nil {
            t.addFull(NSTextField.text("This card has no model on this day. Add one with + Model.", size: 12, color: Palette.mut))
        }
        return t
    }

    private func line(_ cells: [NSView]) -> NSStackView {
        let s = NSStackView(h: cells, spacing: 6)
        s.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        return s
    }

    private func modelCell(_ r: RateRow) -> NSView {
        let name = NSTextField.text(r.model, size: 12, weight: .medium)
        let v = NSStackView(v: [name], spacing: 1)
        if let note = r.note {
            let n = NSTextField.text("ⓘ " + note, size: 11, color: Palette.mut, lines: 2)
            n.toolTip = note
            v.addArrangedSubview(n)
        }
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        return v
    }

    private func pendingLine(_ p: PendingRate, in t: ColumnTable) {
        let model = ChangeField(p.model, placeholder: "model id", label: "Model of the new row on \(card.name)")
        model.onChange = { PricesState.pending?.model = $0 }
        model.onReturn = { [weak self] in self?.savePending() }
        model.onCancel = { [weak self] in PricesState.pending = nil; self?.env.changed() }
        var cells: [NSView] = [model]
        focusField = p.model.isEmpty ? model : nil
        for f in RateField.allCases {
            let n = NumberField(p.values[f] ?? "", label: "\(f.title) price of the new row on \(card.name)", placeholder: "0.00")
            n.onCommit = { [weak self] text in
                PricesState.pending?.values[f] = text
                self?.savePending()
            }
            if focusField == nil, (p.values[f] ?? "").isEmpty { focusField = n }
            cells.append(n)
        }
        t.add(line(cells), cells: cells)
    }

    private func buttons() -> NSView {
        let add = ActionButton("+ Model") { [weak self] in self?.addPending(model: "") }
        let date = ActionButton("New rates from a date…") { [weak self] in self?.newDate() }
        let imp = ActionButton("Import JSON…") { [weak self] in self?.pickImport() }
        let copy = ActionButton("Copy JSON") { [weak self] in self?.copyJSON() }
        var items: [NSView] = [add, date, imp, copy]
        if view.builtIn {
            if view.edited {
                let reset = ActionButton("Reset to built-in", style: .danger) { [weak self] in self?.removeCard(reset: true) }
                items.append(reset)
            }
        } else {
            items.append(ActionButton("Remove card", style: .danger) { [weak self] in self?.removeCard(reset: false) })
        }
        return Wrap(items)
    }

    // MARK: Messages

    private func showMessage(_ m: (ok: Bool, text: String)?) {
        message.clear()
        guard let m else { return }
        message.addFull(AgentUI.message(m.ok ? "✓" : "✕", m.text, ok: m.ok))
    }

    private func finish(_ m: (ok: Bool, text: String)?) {
        PricesState.cardMessage = m
        env.changed()
    }

    private func why(_ e: Error) -> String { (e as? RateProblem)?.text ?? PriceBook.why(e) }

    // MARK: Edits

    private func latest() -> RateCard { env.book.card(card.id)?.card ?? card }

    private func send(_ ok: String, imported: Bool = false, select: String? = nil, _ edit: @escaping (RateCard) throws -> RateCard) {
        let env = env
        let id = card.id
        let base = latest()
        Task { @MainActor in
            do {
                let next = try edit(base)
                try await env.book.save(next, import: imported)
                if let select { PricesState.card = select } else { PricesState.card = id }
                finish((true, ok))
            } catch {
                finish((false, why(error)))
            }
        }
    }

    private func edit(_ f: RateField, model: String, text: String) {
        let day = day
        send("Saved the \(f.title.lowercased()) price of \(model).") { c in
            guard let i = c.index(model: model, on: day) else { throw RateProblem(text: "The row of \(model) is gone. The card changed on home.") }
            return try c.setting(f, at: i, to: text)
        }
    }

    private func addPending(model: String) {
        PricesState.pending = PendingRate(model: model)
        PricesState.focusPending = true
        env.changed()
    }

    private func savePending() {
        guard let p = PricesState.pending, let row = p.rate(validFrom: day) else { return }
        PricesState.pending = nil
        send("Added \(row.model) to \(card.name).") { try $0.adding(row) }
    }

    // MARK: Sheets

    func newDate() {
        let picker = NSDatePicker(frame: NSRect(x: 0, y: 0, width: 160, height: 24))
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .yearMonthDay
        picker.timeZone = TimeZone(identifier: page.tz) ?? .current
        picker.dateValue = Date()
        picker.setAccessibilityLabel("Start day of the new rates")
        let source = day
        let zone = page.tz
        AlertConfirm.show(.init(title: "New rates from a date", info: "The rows of \(CostFormat.day(source)) copy to the new day. Change the prices after.",
                                buttons: ["Add the date", "Cancel"], accessory: picker, focus: picker), in: env.window()) { [weak self] a in
            guard a.button == 0, let self else { return }
            let new = CostFormat.isoDay(picker.dateValue, zone: zone)
            PricesState.days[self.card.id] = new
            self.send("Added the rates from \(CostFormat.day(new)).") { try $0.copying(from: source, to: new) }
        }
    }

    private func newCard() {
        AlertConfirm.input("New rate card", info: "A card holds the price of each model. Name it after the provider.", placeholder: "Open Router", button: "Add",
                           in: env.window()) { [weak self] name in
            guard let self else { return }
            guard let id = RateCard.id(fromName: name) else {
                return self.finish((false, "Use letters or digits in the name of the card."))
            }
            if self.page.cards.contains(where: { $0.card.id == id }) { return self.finish((false, "A card with the id \(id) exists already.")) }
            let c = RateCard(id: id, name: name)
            Task { @MainActor in
                do {
                    try await self.env.book.save(c)
                    PricesState.card = id
                    self.finish((true, "Added the card \(name). Add a model to it."))
                } catch {
                    self.finish((false, self.why(error)))
                }
            }
        }
    }

    private func removeCard(reset: Bool) {
        let name = card.name
        let id = card.id
        AlertConfirm.ask(reset ? "Reset \(name) to the built-in prices?" : "Remove \(name)?",
                         info: reset ? "OverSire drops your changes of this card." : "An account that uses this card stops. Home refuses when an account uses it.",
                         button: reset ? "Reset" : "Remove", critical: true, in: env.window()) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                do {
                    try await self.env.book.remove(card: id)
                    PricesState.card = reset ? id : nil
                    PricesState.days[id] = nil
                    self.finish((true, reset ? "Reset \(name) to the built-in prices." : "Removed \(name)."))
                } catch {
                    self.finish((false, self.why(error)))
                }
            }
        }
    }

    // MARK: Import and export

    private func pickImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Pick a JSON file with one rate card."
        let go: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            guard r == .OK, let url = panel.url, let self else { return }
            do { self.importCard(try Data(contentsOf: url)) } catch { self.finish((false, "OverSire could not read the file.")) }
        }
        if let w = env.window() { panel.beginSheetModal(for: w, completionHandler: go) } else { go(panel.runModal()) }
    }

    /// Reads one card from JSON and sends it. A card with problems goes nowhere: the first lines show.
    func importCard(_ data: Data) {
        do {
            let c = try RateCard.fromJSON(data, existing: env.book.page?.cards.map(\.card) ?? [])
            let problems = c.problems()
            guard problems.isEmpty else { return finish((false, "The file has problems. " + problems.prefix(3).joined(separator: " "))) }
            let id = c.id
            Task { @MainActor in
                do {
                    try await env.book.save(c, import: true)
                    PricesState.card = id
                    finish((true, "Imported \(c.name) with \(c.rows.count) rows."))
                } catch {
                    finish((false, why(error)))
                }
            }
        } catch let e as RateProblem {
            finish((false, e.text))
        } catch {
            finish((false, "The file is not a rate card."))
        }
    }

    private func copyJSON() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(latest()), let text = String(data: data, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        PricesState.cardMessage = (true, "Copied the JSON of \(card.name).")
        showMessage(PricesState.cardMessage)
    }
}
