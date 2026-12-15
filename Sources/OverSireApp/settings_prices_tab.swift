import Cocoa
import OverSireCore

// Settings › Agents › Prices (OVERSIRE-902): the accounts with their cost, the pricing editor and the rate cards.
// Home keeps the prices. Each number on the page is from a view of home. The app does not calculate a cost.

/// What the page keeps between two builds: the selected account and card, and the edits that are not saved.
enum PricesState {
    static var account: String?
    static var anchor: String?
    static var drafts: [String: PricingDraft] = [:]
    static var messages: [String: (ok: Bool, text: String)] = [:]
    static var card: String?
    static var days: [String: String] = [:]
    static var pending: PendingRate?
    static var focusPending = false
    static var cardMessage: (ok: Bool, text: String)?
    /// The fold of the idle accounts is open.
    static var idleOpen = false

    static func reset() {
        idleOpen = false
        account = nil
        anchor = nil
        drafts = [:]
        messages = [:]
        card = nil
        days = [:]
        pending = nil
        focusPending = false
        cardMessage = nil
    }
}

/// What the views of the Prices tab need.
struct PricesEnv {
    var book: PriceBook
    var window: () -> NSWindow?
    /// The page builds again.
    var changed: () -> Void
    /// The day in the zone of home, for the date that a card shows first.
    var today: () -> String
}

/// A number field of the price tables. Return or the end of the edit gives the text, Escape puts the old text back.
final class NumberField: NSTextField, NSTextFieldDelegate {
    var onCommit: ((String) -> Void)?
    private var committed: String

    init(_ value: String, label: String, placeholder: String = "") {
        committed = value
        super.init(frame: .zero)
        stringValue = value
        placeholderString = placeholder
        alignment = .right
        font = .systemFont(ofSize: 12)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(label)
        delegate = self
        setContentHuggingPriority(.init(1), for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func commit() {
        guard stringValue != committed else { return }
        committed = stringValue
        onCommit?(stringValue)
    }

    func controlTextDidEndEditing(_ obj: Notification) { commit() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            commit()
            window?.makeFirstResponder(nil)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            stringValue = committed
            window?.makeFirstResponder(nil)
            return true
        default: return false
        }
    }
}

extension NSTextField {
    /// A label of runs with their own weight, color and size.
    static func rich(_ parts: [(text: String, weight: NSFont.Weight, color: NSColor, size: CGFloat)], lines: Int = 2,
                     alignment: NSTextAlignment = .natural) -> NSTextField {
        let f = NSTextField.text("", size: 12, lines: lines)
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        let s = NSMutableAttributedString()
        for p in parts {
            s.append(NSAttributedString(string: p.text, attributes: [.font: NSFont.systemFont(ofSize: p.size, weight: p.weight), .foregroundColor: p.color,
                                                                      .paragraphStyle: style]))
        }
        f.attributedStringValue = s
        return f
    }
}

extension SettingsPage {
    var pricesEnv: PricesEnv {
        PricesEnv(book: PRICES, window: { [weak self] in self?.view.window }, changed: { [weak self] in self?.reloadSoon() },
                  today: { CostFormat.isoDay(Date(), zone: PRICES.page?.tz ?? TimeZone.current.identifier) })
    }

    /// The page builds again when the prices that it shows changed. A field in edit keeps the page until the edit ends.
    func pricesWatch(_ b: NSStackView) {
        b.addArrangedSubview(AlertsWatch(PriceBook.changed) { [weak self] in self?.reloadWhenIdle() })
    }

    func reloadWhenIdle(tries: Int = 20) {
        guard isEditing, tries > 0 else { return reloadSoon() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.reloadWhenIdle(tries: tries - 1) }
    }

    func pricesTab(_ b: NSStackView) {
        PRICES.refreshIfDue()
        pricesWatch(b)
        let intro = NSTextField.text("OverSire counts tokens. It turns them into an estimated cost with the price of each agent account. "
                                     + "The home daemon keeps the prices, so all your Macs show the same numbers. "
                                     + "A change of price applies again to all past usage, unless the rate has a start date.", size: 12.5, color: Palette.mut, lines: 3)
        intro.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        b.addFull(intro)
        guard let page = PRICES.page else {
            b.addFull(PricesNotice(status: PRICES.status))
            return
        }
        let env = pricesEnv
        let agents = data.agentCatalog.agents
        let model = PricesTabModel(page: page, accounts: data.agentCatalog.accounts.accounts, agents: agents)
        if let a = anchor, a.contains(":"), PricesState.anchor != a {
            PricesState.anchor = a
            PricesState.account = a
        }
        let id = PricesState.account.flatMap { a in page.accounts.contains { $0.account == a } ? a : nil } ?? model.firstShown
        PricesState.account = id
        b.addFull(AccountsPriceCard(model: model, selected: id) { PricesState.account = $0; env.changed() })
        var cards: [NSView] = []
        if let v = id.flatMap({ i in page.accounts.first { $0.account == i } }) {
            cards.append(PricingEditor(view: v, page: page, agents: v.agentNames(agents), env: env))
        }
        let rates = RateCardsView(page: page, env: env)
        rates.identifier = SettingsAnchor.prices.id
        cards.append(rates)
        b.addFull(CardGrid(cards, minWidth: 380, gap: 14))
    }
}

/// The page when home keeps no prices or does not answer.
final class PricesNotice: NSStackView {
    init(status: PriceBook.Status) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        translatesAutoresizingMaskIntoConstraints = false
        switch status {
        case .idle, .loading:
            addFull(NSTextField.text("OverSire reads the prices from the home daemon…", size: 12, color: Palette.dim))
        case .oldHome:
            addFull(Banner(.warning, title: "Update oversire", body: status.text))
        default:
            addFull(Banner(.warning, title: "OverSire cannot show the prices.", body: status.text))
        }
    }
    required init(coder: NSCoder) { fatalError() }
}

// MARK: Accounts

/// The card "Agent accounts": the table of the accounts and the legend.
final class AccountsPriceCard: Card {
    init(model: PricesTabModel, selected: String?, onSelect: @escaping (String) -> Void) {
        super.init(padding: 12, spacing: 8)
        setAccessibilityLabel("Agent accounts")
        add(NSStackView(h: [NSTextField.text("Agent accounts", size: 13, weight: .semibold),
                            NSTextField.text("your accounts · this period", size: 11.5, color: Palette.mut), Spacer()], spacing: 8))
        add(AccountPricesTable(model: model, selected: selected, onSelect: onSelect))
        add(NSTextField.text("◷ Subscription: a fixed fee for each period. ▦ Rate card: a price for each 1M tokens of each model. ○ Not priced: tokens only. "
                             + "The percent is the fee as a part of the list price: a subscription is the best deal when it is small.",
                             size: 11.5, color: Palette.mut, lines: 3))
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class AccountPricesTable: ColumnTable {
    static let titles = ["Account", "Login", "Pricing", "Tokens", "At list price", "Est. cost"]

    /// The rows of the idle accounts and their rules. The fold hides them in place, so the focus stays on its button.
    private var idleViews: [NSView] = []
    private var fold: IdleFoldRow?
    private var selectedIdle = false

    init(model: PricesTabModel, selected: String?, onSelect: @escaping (String) -> Void) {
        super.init(shares: [0.22, 0.12, 0.32, 0.11, 0.11, 0.12])
        identifier = NSUserInterfaceItemIdentifier("prices-accounts")
        setAccessibilityLabel("Agent accounts and their prices")
        head(Self.titles, right: [3, 4, 5])
        func addRow(_ m: PriceRowModel) {
            let cells = Self.cells(m)
            let row = Row(cells, height: 48, inset: Self.inset, label: m.label) { onSelect(m.account) }
            row.selected = selected == m.account
            add(row, cells: row.stack.arrangedSubviews)
        }
        model.rows.forEach(addRow)
        guard !model.idle.isEmpty else { return }
        let fold = IdleFoldRow(title: model.idleTitle, count: model.idle.count, open: PricesState.idleOpen) { [weak self] in self?.toggleIdle() }
        selectedIdle = selected.map { s in model.idle.contains { $0.account == s } } ?? false
        add(fold, cells: [])
        self.fold = fold
        let before = arrangedSubviews.count
        model.idle.forEach(addRow)
        idleViews = Array(arrangedSubviews[before...])
        applyIdle()
    }
    required init(coder: NSCoder) { fatalError() }

    private func toggleIdle() {
        PricesState.idleOpen.toggle()
        applyIdle()
    }

    private func applyIdle() {
        let open = PricesState.idleOpen
        idleViews.forEach { $0.isHidden = !open }
        fold?.selected = selectedIdle && !open
        fold?.show(open: open, selectedInside: selectedIdle)
    }

    private static func wrapped(_ v: NSView) -> NSView {
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        let s = NSStackView(v: [v], spacing: 0)
        s.setContentHuggingPriority(.init(1), for: .horizontal)
        return s
    }

    /// The cells of one line: account, login, pricing, tokens, list value and cost.
    static func cells(_ m: PriceRowModel) -> [NSView] {
        let account = NSStackView(v: [NSTextField.text(m.title, size: 12, weight: .semibold, lines: 2),
                                      NSTextField.text(m.sub, size: 11, color: Palette.mut, lines: 2)], spacing: 1)
        account.setContentHuggingPriority(.init(1), for: .horizontal)
        let login = NSTextField.text(m.login, size: 12, lines: 1)
        let pricing = NSTextField.rich([("\(m.mark) \(m.kind)", .semibold, Palette.fg, 12), (m.detail.isEmpty ? "" : " · " + m.detail, .regular, Palette.fg, 12)])
        let tokens = NSTextField.text(m.tokens, size: 12, color: m.tokens == "—" ? Palette.mut : Palette.fg)
        let list = NSTextField.text(m.list, size: 12, color: m.listWarn ? Palette.warn : Palette.mut)
        var parts: [(text: String, weight: NSFont.Weight, color: NSColor, size: CGFloat)] = [(m.cost, .regular, Palette.fg, 12)]
        if let share = m.share { parts.append(("  · \(share)", .regular, Palette.mut, 11)) }
        let cost = NSTextField.rich(parts, lines: 1, alignment: .right)
        for f in [tokens, list, cost] { f.alignment = .right }
        return [account, login, wrapped(pricing), tokens, list, cost].map { v in
            v.setContentHuggingPriority(.init(1), for: .horizontal)
            return v
        }
    }
}

/// The row "4 idle accounts" with its disclosure button. The button takes the focus, not the row.
final class IdleFoldRow: Row {
    let button: NSButton
    private let title: String
    private let count: Int

    init(title: String, count: Int, open: Bool, toggle: @escaping () -> Void) {
        self.title = title
        self.count = count
        let button = NSButton(title: "", target: nil, action: nil)
        button.bezelStyle = .disclosure
        button.setButtonType(.pushOnPushOff)
        button.state = open ? .on : .off
        self.button = button
        let text = NSStackView(v: [NSTextField.text(title, size: 12, weight: .semibold, lines: 1),
                                   NSTextField.text(PricesTabModel.idleSub, size: 11, color: Palette.mut, lines: 2)], spacing: 1)
        let account = NSStackView(h: [button, text], spacing: 6)
        account.setContentHuggingPriority(.init(1), for: .horizontal)
        super.init([account, Spacer()], height: 48, inset: ColumnTable.inset, label: title, onClick: toggle)
        button.target = self
        button.action = #selector(press)
        setAccessibilityRole(.group)
        show(open: open, selectedInside: false)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func press() { onClick?() }

    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }

    func show(open: Bool, selectedInside: Bool) {
        button.state = open ? .on : .off
        let verb = open ? "Hide" : "Show"
        button.setAccessibilityLabel("\(verb) the \(count) idle accounts")
        button.setAccessibilityExpanded(open)
        setAccessibilityLabel("\(title), \(PricesTabModel.idleSub)" + (selectedInside && !open ? ". The selected account is in it." : ""))
    }
}

// MARK: Pricing editor

/// The editor of the pricing of one account. Save sends it to home. The box shows the numbers of home.
final class PricingEditor: Card {
    private let env: PricesEnv
    private let view: AccountPriceView
    private let page: PricesPage
    private let content: NSStackView = {
        let s = NSStackView(v: [], spacing: 10)
        s.distribution = .fill
        return s
    }()
    private let mathHolder = NSStackView(v: [], spacing: 0)
    private let footer = NSStackView(v: [], spacing: 6)
    private let saved: PricingDraft
    private var draft: PricingDraft

    static let renewMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    init(view: AccountPriceView, page: PricesPage, agents: [String], env: PricesEnv) {
        self.env = env
        self.view = view
        self.page = page
        let first = page.cards.first { !$0.builtIn }?.card.id ?? page.cards.first?.card.id
        saved = PricingDraft(view.pricing, firstCard: first)
        draft = PricesState.drafts[view.account] ?? saved
        super.init(padding: 12, spacing: 10)
        setAccessibilityLabel("Pricing of \(title)")
        body.distribution = .fill
        add(content)
        build(agents)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var title: String { view.label ?? view.account }
    private var dirty: Bool { draft != saved }

    private func build(_ agents: [String]) {
        content.clear()
        let none = view.macLogin == true ? "sessions with no account" : "no agent yet"
        let who = agents.isEmpty ? none : "agents " + agents.joined(separator: ", ")
        let name = NSTextField.text(title, size: 13, weight: .semibold)
        name.setContentCompressionResistancePriority(.init(800), for: .horizontal)
        content.addFull(NSStackView(h: [name, NSTextField.text(who, size: 11.5, color: Palette.mut), Spacer()], spacing: 8))
        content.addFull(radios(agents))
        switch draft.kind {
        case .subscription: subscription(agents)
        case .card: rateCard()
        default: content.addFull(NSTextField.text("The tokens of this account show as not priced.", size: 12, color: Palette.mut, lines: 2))
        }
        content.addFull(mathHolder)
        let filler = NSView()
        filler.translatesAutoresizingMaskIntoConstraints = false
        filler.setContentHuggingPriority(.init(1), for: .vertical)
        content.addArrangedSubview(filler)
        content.addFull(footer)
        refreshState()
    }

    private func radios(_ agents: [String]) -> NSView {
        let kinds: [(PricingKind, String)] = [(.subscription, "Subscription"), (.card, "Rate card"), (.none, "Not priced")]
        let buttons = kinds.map { kind, title -> NSButton in
            let b = NSButton(radioButtonWithTitle: title, target: self, action: #selector(pickKind(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(kind.rawValue)
            b.state = draft.kind == kind ? .on : .off
            b.font = .systemFont(ofSize: 12.5)
            b.setAccessibilityLabel("Pricing of \(self.title): \(title)")
            return b
        }
        agentsForBuild = agents
        return NSStackView(v: [NSTextField.text("Pricing", size: 11.5, color: Palette.mut), NSStackView(h: buttons, spacing: 14)], spacing: 6)
    }
    private var agentsForBuild: [String] = []

    @objc private func pickKind(_ b: NSButton) {
        guard let raw = b.identifier?.rawValue else { return }
        draft.kind = PricingKind(rawValue: raw)
        keep()
        build(agentsForBuild)
    }

    private func keep() { PricesState.drafts[view.account] = dirty ? draft : nil }

    private func field(_ value: String, label: String, placeholder: String = "", _ set: @escaping (String) -> Void) -> ChangeField {
        let f = ChangeField(value, placeholder: placeholder, label: label)
        f.alignment = .right
        f.onChange = { [weak self] v in
            set(v)
            self?.keep()
            self?.refreshState()
        }
        f.onReturn = { [weak self] in self?.save() }
        f.onCancel = { [weak self] in self?.revert() }
        return f
    }

    private func subscription(_ agents: [String]) {
        let fee = field(draft.fee, label: "Fee of \(title) in USD", placeholder: "200") { [weak self] in self?.draft.fee = $0 }
        let period = AgentUI.wide(PopUp(["Monthly", "Yearly"], selected: draft.period == .yearly ? 1 : 0, label: "Period of the fee of \(title)") { [weak self] i in
            guard let self else { return }
            self.draft.period = i == 1 ? .yearly : .monthly
            self.keep()
            self.build(agents)
        })
        let day = field(draft.renewDay, label: "Renew day of \(title)", placeholder: "1") { [weak self] in self?.draft.renewDay = $0 }
        var cols: [NSView] = [AgentUI.labeled("Fee (USD)", fee), AgentUI.labeled("Period", period)]
        if draft.period == .yearly {
            let month = AgentUI.wide(PopUp(Self.renewMonths, selected: (Int(draft.renewMonth) ?? 1) - 1, label: "Renew month of \(title)") { [weak self] i in
                self?.draft.renewMonth = String(i + 1)
                self?.keep()
                self?.refreshState()
            })
            cols.append(AgentUI.labeled("Renews in", month))
        }
        cols.append(AgentUI.labeled("Renews on day", day))
        content.addFull(AgentUI.columns(cols))
        let cards = page.cards
        let titles = cards.map { $0.builtIn ? "\($0.card.name) (reference card)" : $0.card.name }
        let sel = cards.firstIndex { $0.card.id == draft.weighCard } ?? 0
        let weigh = AgentUI.wide(PopUp(titles, selected: sel, label: "Weigh the tokens of \(title) with") { [weak self] i in
            self?.draft.weighCard = cards[i].card.id
            self?.keep()
            self?.refreshState()
        })
        content.addFull(AgentUI.labeled("Weigh the tokens with", weigh))
    }

    private func rateCard() {
        let cards = page.cards
        let sel = cards.firstIndex { $0.card.id == draft.card } ?? 0
        if draft.card.isEmpty, let c = cards.first { draft.card = c.card.id }
        let pick = AgentUI.wide(PopUp(cards.map { $0.card.name }, selected: sel, label: "Rate card of \(title)") { [weak self] i in
            self?.draft.card = cards[i].card.id
            self?.keep()
            self?.refreshState()
        })
        let discount = field(draft.discount, label: "Discount of \(title) in percent", placeholder: "0") { [weak self] in self?.draft.discount = $0 }
        content.addFull(AgentUI.columns([AgentUI.labeled("Card", pick), AgentUI.labeled("Discount (%)", discount)]))
        content.addFull(NSTextField.text("The model of each agent picks the row on this card. The discount multiplies with the discount of the card.",
                                         size: 11, color: Palette.mut, lines: 2))
    }

    // MARK: State

    private func refreshState() {
        mathHolder.clear()
        footer.clear()
        if draft.kind == .subscription { mathHolder.addFull(mathBox()) }
        let (_, problems) = draft.pricing(account: view.account)
        if dirty, !problems.isEmpty {
            footer.addFull(NSTextField.text("⚠ " + problems.joined(separator: " "), size: 11.5, color: Palette.warn, lines: 3))
        }
        if let m = PricesState.messages[view.account] {
            footer.addFull(AgentUI.message(m.ok ? "✓" : "✕", m.text, ok: m.ok))
        }
        let revert = ActionButton("Revert", style: .ghost) { [weak self] in self?.revert() }
        revert.isEnabled = dirty
        revert.setAccessibilityLabel("Revert the pricing of \(title)")
        let save = ActionButton("Save", style: .primary) { [weak self] in self?.save() }
        save.isEnabled = dirty && problems.isEmpty
        save.setAccessibilityLabel("Save the pricing of \(title)")
        footer.addFull(NSStackView(h: [Spacer(), revert, save], spacing: 8))
    }

    /// The box with the numbers of home. A change that is not saved has no numbers yet: the app does not calculate them.
    private func mathBox() -> NSView {
        let box = Box(fill: Palette.bg, border: Palette.line, radius: 8)
        let stack = NSStackView(v: [NSTextField.text("How OverSire spreads the fee", size: 12.5, weight: .semibold)], spacing: 6)
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        func line(_ label: String, _ value: String, bold: Bool = false) -> NSView {
            let l = NSTextField.text(label, size: 12, color: Palette.mut, lines: 2)
            let v = NSTextField.text(value, size: 12, weight: bold ? .semibold : .regular)
            v.alignment = .right
            v.setContentCompressionResistancePriority(.required, for: .horizontal)
            return NSStackView(h: [l, Spacer(), v], spacing: 12)
        }
        if dirty || saved.kind != .subscription {
            stack.addFull(NSTextField.text("Save to see the new factor.", size: 12, color: Palette.mut))
        } else if let m = PricingMath(view, zone: page.tz, cards: page.cards) {
            stack.addFull(line(m.usageLabel, m.usage))
            stack.addFull(line("Fee for the period", m.fee))
            stack.addFull(line("Factor: fee ÷ list value", m.factor, bold: true))
            if let l = m.exampleLabel, let e = m.example { stack.addFull(line(l, e, bold: true)) }
            stack.addFull(NSTextField.text(m.note, size: 12, color: Palette.mut, lines: 3))
        } else {
            stack.addFull(NSTextField.text("The factor shows when the account has usage in this period.", size: 12, color: Palette.mut, lines: 2))
        }
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor), stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.topAnchor.constraint(equalTo: box.topAnchor), stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        box.setAccessibilityElement(true)
        box.setAccessibilityLabel("How OverSire spreads the fee")
        return box
    }

    private func revert() {
        draft = saved
        PricesState.drafts[view.account] = nil
        PricesState.messages[view.account] = nil
        build(agentsForBuild)
    }

    /// Sends the pricing. A bad number shows its problem and sends nothing.
    func save() {
        let (record, problems) = draft.pricing(account: view.account)
        guard let record else {
            PricesState.messages[view.account] = (false, problems.joined(separator: " "))
            refreshState()
            return
        }
        guard dirty else { return }
        let account = view.account
        let env = env
        Task { @MainActor in
            do {
                try await env.book.save(record)
                PricesState.drafts[account] = nil
                PricesState.messages[account] = (true, "Saved.")
            } catch {
                PricesState.messages[account] = (false, PriceBook.why(error))
            }
            env.changed()
        }
    }
}

// MARK: Unpriced models

/// "⚠ 1 model has tokens and no price on any card." with a link that adds the model to the shown card.
final class UnpricedBanner: Box {
    init(models: [UnpricedModel], add: @escaping (String) -> Void) {
        super.init(fill: nil, border: Palette.warn, radius: 6)
        let n = models.count
        let text = NSTextField.text("\(n) model\(n == 1 ? " has" : "s have") tokens and no price on any card. Insights shows \(n == 1 ? "its" : "their") tokens, "
                                    + "and \(n == 1 ? "its" : "their") cost as “not priced”.", size: 12, lines: 3)
        text.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let first = models[0].model
        let link = ActionButton(n == 1 ? "Add it" : "Add \(first)", style: .link) { add(first) }
        link.setAccessibilityLabel("Add \(first) to the shown rate card")
        let mark = NSTextField.text("⚠", size: 12, weight: .bold, color: Palette.warn)
        let row = NSStackView(h: [mark, text, link], spacing: 8, align: .top)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 7), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Warning: \(n) model\(n == 1 ? " has" : "s have") tokens and no price on any card")
    }
    required init?(coder: NSCoder) { fatalError() }
}
