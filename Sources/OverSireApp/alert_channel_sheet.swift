import Cocoa
import OverSireCore

/// Add a channel: the kind, a name and the webhook URL. The URL goes to the cloud in the call only.
/// The sheet clears the field when it closes. No file, default or Keychain item keeps it.
final class AlertChannelSheet: NSViewController, NSTextFieldDelegate {
    static let fallback = [NotifierKind(kind: "discord", title: "Discord", available: true)]

    private let kinds: [NotifierKind]
    private let add: (String, String, String) async -> Result<AlertChannel, AlertsError>
    private let test: (String, String) async -> AlertTestResult
    private(set) var kind: String
    let name = NSTextField()
    let url = NSSecureTextField()
    private let cards = NSStackView(h: [], spacing: 8)
    private let help = NSTextField.text("", size: 11.5, color: Palette.dim, lines: 3)
    private let errorText = NSTextField.text("", size: 12, weight: .medium, color: Palette.bad, lines: 3)
    private lazy var errorRow = NSStackView(h: [Glyph(.bad, size: 12), errorText], spacing: 6, align: .top)
    private let status = NSTextField.text("", size: 12, color: Palette.ok, lines: 2)
    private var addButton: ActionButton!
    private var testButton: ActionButton!
    private var busy = false

    init(kinds: [NotifierKind], add: @escaping (String, String, String) async -> Result<AlertChannel, AlertsError>,
         test: @escaping (String, String) async -> AlertTestResult) {
        self.kinds = kinds.isEmpty ? Self.fallback : kinds
        self.add = add
        self.test = test
        kind = self.kinds.first(where: \.available)?.kind ?? "discord"
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField.text("Add a channel", size: 15, weight: .semibold)
        let sub = NSTextField.text("OverSire cloud sends the alerts of waiting sessions to this channel.", size: 12.5, color: Palette.mut, lines: 2)
        cards.distribution = .fillEqually
        cards.setAccessibilityElement(true)
        cards.setAccessibilityRole(.radioGroup)
        cards.setAccessibilityLabel("Kind of channel")
        renderCards()

        name.placeholderString = "#agent-alerts"
        name.setAccessibilityLabel("Name")
        name.delegate = self
        url.placeholderString = "https://discord.com/api/webhooks/…"
        url.setAccessibilityLabel("Webhook URL")
        url.delegate = self
        errorRow.isHidden = true
        renderHelp()

        let lock = Glyph("lock", color: Palette.mut, size: 13)
        let info = NSTextField.text("The cloud seals the URL in its vault. This Mac and the daemons do not keep it. To change it, remove the channel and add it again.",
                                    size: 12, color: Palette.mut, lines: 3)
        let infoRow = NSStackView(h: [lock, info], spacing: 10, align: .top)
        infoRow.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        let infoBox = Box(fill: Palette.raise, border: Palette.line, radius: 10)
        infoBox.addSubview(infoRow)
        NSLayoutConstraint.activate([
            infoRow.leadingAnchor.constraint(equalTo: infoBox.leadingAnchor), infoRow.trailingAnchor.constraint(equalTo: infoBox.trailingAnchor),
            infoRow.topAnchor.constraint(equalTo: infoBox.topAnchor), infoRow.bottomAnchor.constraint(equalTo: infoBox.bottomAnchor),
        ])

        testButton = ActionButton("Send test") { [weak self] in self?.sendTest() }
        let cancel = ActionButton("Cancel", key: "\u{1b}") { [weak self] in self?.close() }
        addButton = ActionButton("Add", style: .primary, key: "\r") { [weak self] in self?.confirm() }
        let foot = NSStackView(h: [testButton, status, Spacer(), cancel, addButton], spacing: 8)

        let stack = NSStackView(v: [], spacing: 14)
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 22, right: 24)
        let headCol = NSStackView(v: [title, sub], spacing: 4)
        for v in [headCol, cards, Self.field("Name", name), Self.field("Webhook URL", url, extra: [errorRow, help]), infoBox, foot] as [NSView] { stack.addFull(v) }
        stack.widthAnchor.constraint(equalToConstant: 552).isActive = true
        view = stack
        updateButtons()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(name)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        url.stringValue = ""
    }

    /// A label over a field, as in the preview.
    private static func field(_ label: String, _ f: NSTextField, extra: [NSView] = []) -> NSView {
        let l = NSTextField.text(label, size: 12.5, weight: .semibold)
        let v = NSStackView(v: [], spacing: 5)
        v.addArrangedSubview(l)
        v.addFull(f)
        extra.forEach { v.addFull($0) }
        return v
    }

    private func renderCards() {
        cards.clear()
        for k in kinds {
            let on = k.kind == kind
            let note = k.available ? "Webhook" : "Later"
            let col = NSStackView(v: [NSTextField.text(k.title, size: 12.5, weight: .semibold, color: k.available ? (on ? Palette.acc : Palette.fg) : Palette.dim),
                                      NSTextField.text(note, size: 11, color: Palette.dim)], spacing: 2)
            let card = Row([col, Spacer()], height: 50, inset: 10, label: "\(k.title), \(note)",
                           onClick: k.available ? { [weak self] in self?.pick(k.kind) } : nil)
            card.radius = 10
            card.borderWidth = on ? 2 : 1
            card.restFill = on ? Palette.acc.withAlphaComponent(0.12) : Palette.raise
            card.restBorder = on ? Palette.acc : Palette.line
            card.setAccessibilityRole(.radioButton)
            card.setAccessibilityValue(on ? 1 : 0)
            card.setAccessibilityEnabled(k.available)
            if !k.available { card.toolTip = "\(k.title) comes later." }
            cards.addArrangedSubview(card)
        }
    }

    private func renderHelp() {
        let h = kinds.first { $0.kind == kind }?.help ?? "In Discord: Server Settings › Integrations › Webhooks › New Webhook › Copy Webhook URL."
        help.stringValue = h.replacingOccurrences(of: "**", with: "")
    }

    private func pick(_ k: String) {
        kind = k
        renderCards()
        renderHelp()
    }

    private var nameText: String { name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var urlText: String { url.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === url { showError(nil) }
        updateButtons()
    }

    private func updateButtons() {
        addButton?.isEnabled = !busy && !nameText.isEmpty && !urlText.isEmpty
        testButton?.isEnabled = !busy && !urlText.isEmpty
    }

    /// Shows the text of the cloud under the URL. Nil hides it.
    func showError(_ text: String?) {
        errorText.stringValue = text ?? ""
        errorRow.isHidden = text == nil
    }

    /// For --uishots: the fields with sample text.
    func fill(name n: String, url u: String) {
        name.stringValue = n
        url.stringValue = u
        updateButtons()
    }

    func showStatus(_ text: String, ok: Bool = true) {
        status.stringValue = text
        status.textColor = ok ? Palette.ok : Palette.bad
    }

    private func sendTest() {
        let k = kind, u = urlText
        guard !u.isEmpty, !busy else { return }
        busy = true
        updateButtons()
        showError(nil)
        showStatus("Sending…", ok: true)
        status.textColor = Palette.dim
        Task { @MainActor in
            let r = await test(k, u)
            busy = false
            updateButtons()
            if r.ok { showStatus("Sent. Look in the channel.") } else { showStatus(""); showError(r.message) }
        }
    }

    private func confirm() {
        let k = kind, n = nameText, u = urlText
        guard !n.isEmpty, !u.isEmpty, !busy else { return }
        busy = true
        updateButtons()
        showError(nil)
        showStatus("Adding…")
        status.textColor = Palette.dim
        Task { @MainActor in
            let r = await add(k, n, u)
            busy = false
            updateButtons()
            switch r {
            case .success: close()
            case .failure(let m):
                showStatus("")
                showError(m.text)
            }
        }
    }

    private func close() {
        url.stringValue = ""
        if let p = presentingViewController { p.dismiss(self) } else { view.window?.close() }
    }
}
