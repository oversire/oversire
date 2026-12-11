import AppKit
import OverSireCore

// ─── Click toast ─────────────────────────────────────────────────────────────
// The result of a click on a client (OVERSIRE-528). One line at the bottom right. It hides after 6 s.

final class ClickToast: NSPanel {
    private(set) static var current: ClickToast?

    init(_ text: String, bad: Bool) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 40), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let root = Box(fill: Palette.panel, border: Palette.line, radius: 9)
        contentView = root
        let row = NSStackView(h: [Glyph(bad ? .warning : .ok, size: 13), NSTextField.text(text, size: 12, color: Palette.fg, lines: 2)], spacing: 8)
        row.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 14)
        root.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: root.leadingAnchor), row.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            row.topAnchor.constraint(equalTo: root.topAnchor), row.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])
        setAccessibilityLabel(text)
        row.layoutSubtreeIfNeeded()
        setContentSize(row.fittingSize)
    }

    /// Replaces the toast that shows.
    @MainActor static func show(_ text: String, bad: Bool) {
        current?.orderOut(nil)
        let t = ClickToast(text, bad: bad)
        current = t
        t.present()
    }

    private func present() {
        if let v = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            setFrameOrigin(NSPoint(x: v.maxX - frame.width - 16, y: v.minY + 16))
        }
        orderFrontRegardless()
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: accessibilityLabel() ?? "", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        guard !UIShots.shooting else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.orderOut(nil) }
    }
}

/// A toast inside the window, at the bottom center, with an optional action such as Undo. It sits above the large view.
/// A new toast replaces the old one. There is no key for the action.
final class PageToast: NSView {
    private(set) static weak var current: PageToast?
    let text: String
    private(set) var button: ActionButton?
    private var run: (() -> Void)?

    private init(_ text: String, action: (title: String, run: () -> Void)?) {
        self.text = text
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        layer?.shadowOpacity = 0.4
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        var views: [NSView] = [NSTextField.text("✓", size: 12.5, weight: .bold, color: Palette.ok), NSTextField.text(text, size: 12.5, color: Palette.fg)]
        if let action {
            run = action.run
            let b = ActionButton(action.title, style: .link) { [weak self] in self?.perform() }
            b.setAccessibilityLabel("\(action.title): \(text)")
            button = b
            views.append(b)
        }
        let row = NSStackView(h: views, spacing: 10)
        row.edgeInsets = NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.backgroundColor = Palette.raise.cgColor
        layer?.borderColor = Palette.line.cgColor
    }
    override var wantsUpdateLayer: Bool { true }

    /// Shows the toast and hides it after `seconds`. A shot keeps it.
    @MainActor @discardableResult
    static func show(_ text: String, action: (title: String, run: () -> Void)? = nil, in window: NSWindow?, for seconds: TimeInterval = 5,
                     schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = ChangeBus.mainAfter) -> PageToast {
        current?.dismiss()
        let t = PageToast(text, action: action)
        current = t
        guard let root = window?.contentView else { return t }
        root.addSubview(t)
        NSLayoutConstraint.activate([
            t.centerXAnchor.constraint(equalTo: root.centerXAnchor), t.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -28),
            t.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
        ])
        NSAccessibility.post(element: t, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        if !UIShots.shooting { schedule(seconds) { [weak t] in t?.dismiss() } }
        return t
    }

    /// Puts the toast above views that came later, such as the large view.
    func raise() {
        guard let root = superview else { return }
        root.addSubview(self, positioned: .above, relativeTo: nil)
    }

    func perform() {
        let r = run
        dismiss()
        r?()
    }

    func dismiss() {
        removeFromSuperview()
        if PageToast.current === self { PageToast.current = nil }
    }
}

/// The words of a read from the source app on a client.
enum ClientWords {
    /// The machine of the source app. The app sets it. Nil: Full mode.
    nonisolated(unsafe) static var source: (() -> String?)?

    static func loading(_ plain: String) -> String { source?().map { "Loading from \($0)…" } ?? plain }
    static func failed(_ plain: String) -> String { source?().map { "Could not load from \($0)." } ?? plain }
}
