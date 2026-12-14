import Cocoa
import OverSireCore

// Shared parts of Settings › Agents › Agents and Accounts (OVERSIRE-888).

/// The calls to the daemon of this Mac. Tests and --uishots replace them.
struct AgentCalls {
    var importer: (AgentAccountImportRequest) async throws -> AgentAccountImportResult
    var check: (String) async throws -> AgentAccountCheck
    var test: (String) async throws -> AgentTestResult

    static var shared = AgentCalls(
        importer: { try await MachinesController.shared.local.importAgentAccounts($0) },
        check: { try await MachinesController.shared.local.checkAgentAccount($0) },
        test: { try await MachinesController.shared.local.testAgent($0) })
}

/// The secret keys on home, with no values. The page reads them again after 30 s.
enum AgentKeyCache {
    static var keys: [AgentSecretKey]?
    static var at: Date?

    static func load(_ s: AgentSecrets, force: Bool = false) {
        guard force || at.map({ Date().timeIntervalSince($0) > 30 }) ?? true else { return }
        at = Date()
        Task { @MainActor in
            guard let k = try? await s.list().keys, k != keys else { return }
            keys = k
            ChangeBus.shared.post(.config())
        }
    }
}

/// The plan of the import, read from the local daemon with `dryRun`. One read each 10 minutes.
final class ImportScan {
    static let shared = ImportScan()
    static let every: TimeInterval = 600

    private(set) var plan: [ImportScript] = []
    private(set) var at: Date?
    private(set) var failed = false
    private var busy = false
    var now: () -> Date = Date.init

    /// The scripts that an import makes accounts of.
    var pending: [ImportScript] { plan.filter { !$0.exists && $0.skipped == nil } }

    func seed(_ p: [ImportScript]) {
        plan = p
        at = now()
        failed = false
    }

    func scanIfDue(_ calls: AgentCalls, force: Bool = false) {
        guard !busy, force || at.map({ now().timeIntervalSince($0) > Self.every }) ?? true else { return }
        busy = true
        at = now()
        Task { @MainActor in
            defer { busy = false }
            do {
                let r = try await calls.importer(AgentAccountImportRequest(dryRun: true))
                failed = false
                if r.plan.scripts != plan {
                    plan = r.plan.scripts
                    ChangeBus.shared.post(.config())
                }
            } catch {
                failed = true
                plan = []
            }
        }
    }

    func reset() {
        plan = []
        at = nil
    }
}

/// A text field that reports each change.
final class ChangeField: NSTextField, NSTextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onReturn: (() -> Void)?
    /// Escape. Without it, Escape goes on to the sheet or the window.
    var onCancel: (() -> Void)?

    init(_ value: String, placeholder: String = "", label: String, mono: Bool = false) {
        super.init(frame: .zero)
        stringValue = value
        placeholderString = placeholder
        font = mono ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(label)
        delegate = self
        setContentHuggingPriority(.init(1), for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    func controlTextDidChange(_ obj: Notification) { onChange?(stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)), let onCancel {
            onCancel()
            return true
        }
        guard sel == #selector(NSResponder.insertNewline(_:)), let onReturn else { return false }
        onReturn()
        return true
    }
}

/// The same for a secret. The value never leaves this field except to home.
final class SecretField: NSSecureTextField, NSTextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onReturn: (() -> Void)?

    init(placeholder: String, label: String) {
        super.init(frame: .zero)
        placeholderString = placeholder
        font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(label)
        delegate = self
        setContentHuggingPriority(.init(1), for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    func controlTextDidChange(_ obj: Notification) { onChange?(stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard sel == #selector(NSResponder.insertNewline(_:)), let onReturn else { return false }
        onReturn()
        return true
    }
}

enum AgentUI {
    /// A caption above a control, and an optional note below it.
    static func labeled(_ title: String, _ control: NSView, note: String? = nil) -> NSStackView {
        let v = NSStackView(v: [NSTextField.text(title, size: 12, color: Palette.fg), control], spacing: 4)
        control.setContentHuggingPriority(.init(1), for: .horizontal)
        if let note { v.addArrangedSubview(NSTextField.text(note, size: 11, color: Palette.dim, lines: 2)) }
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        return v
    }

    /// Equal columns in one row.
    static func columns(_ views: [NSView], spacing: CGFloat = 12) -> NSStackView {
        let s = NSStackView(h: views, spacing: spacing, align: .top)
        s.distribution = .fillEqually
        return s
    }

    /// A pop-up that stretches to the column.
    static func wide(_ p: PopUp) -> PopUp {
        p.controlSize = .regular
        p.font = .systemFont(ofSize: 12)
        p.setContentHuggingPriority(.init(1), for: .horizontal)
        return p
    }

    /// A line with a mark and a color: the mark carries the state, not only the color.
    static func message(_ mark: String, _ text: String, ok: Bool = false) -> NSView {
        EnvEditor.message(mark, text, ok ? Palette.ok : Palette.bad)
    }

    /// A box with a monospace body, for the command and the env preview.
    static func preview(title: String, lines: [NSView]) -> NSView {
        let box = Box(fill: Palette.bg, border: Palette.line, radius: 6)
        let stack = NSStackView(v: [NSTextField.text(title, size: 11, color: Palette.mut)] + lines, spacing: 3)
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor), stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.topAnchor.constraint(equalTo: box.topAnchor), stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        for l in lines { l.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true }
        box.setAccessibilityElement(true)
        box.setAccessibilityLabel(title + ". " + lines.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: ". "))
        return box
    }

    static func mono(_ s: String, color: NSColor = Palette.fg) -> NSTextField {
        NSTextField.text(s, size: 12, color: color, lines: 0, mono: true)
    }

    /// The secret calls of one agent or account for the env editor. nil: no home.
    static func secretOps(places: AgentPlaces, keys: [AgentSecretKey]?, scope: String, agent: String,
                          set: @escaping (String, String) async throws -> Void, remove: @escaping (String) async throws -> Void,
                          failed: @escaping (String, Error) -> Void) -> EnvEditor.Secrets? {
        guard let home = places.home else { return nil }
        let m = AgentsModel(shared: [], local: [], offer: [], places: places, keys: keys, device: scope)
        func run(_ what: String, _ op: @escaping () async throws -> Void) {
            Task { @MainActor in
                do { try await op() } catch { failed(what, error) }
            }
        }
        return EnvEditor.Secrets(home: home,
                                 note: { m.secretNote(agent: agent, scope: scope, key: $0) },
                                 missingText: { m.missingText($0) },
                                 set: { k, v in run("save") { try await set(k, v) } },
                                 remove: { k in run("remove") { try await remove(k) } })
    }
}
