import Cocoa
import OverSireCore
import UniformTypeIdentifiers

// ─── The description editor ──────────────────────────────────────────────────
// A Markdown editor that replaces the Description card in place. The OverSire block is not in the text.
// The text rules are in description_edit.swift. The save runs in the page, through DescriptionSaver.

/// A pasted image or image file.
struct PastedFile {
    let data: Data
    let name: String?
    let mime: String
}

final class DescriptionTextView: SnapTextView {
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    var onFormat: ((MarkdownFormat) -> Void)?
    /// Nil: a paste is always text.
    var onFile: ((PastedFile) -> Void)?

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        onFile == nil ? super.readablePasteboardTypes : super.readablePasteboardTypes + [.png, .tiff, .fileURL]
    }

    override func paste(_ sender: Any?) {
        guard let onFile else { return super.paste(sender) }
        switch PasteContent(.general) {
        case .image(let png): onFile(PastedFile(data: png, name: nil, mime: "image/png"))
        case .files(let urls):
            if let u = urls.first(where: { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) ?? false }),
               let d = try? Data(contentsOf: u) {
                onFile(PastedFile(data: d, name: u.lastPathComponent, mime: UTType(filenameExtension: u.pathExtension)?.preferredMIMEType ?? "image/png"))
            } else {
                super.paste(sender)
            }
        case .text: super.paste(sender)
        }
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let m = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if m == .command {
            if e.keyCode == 36 || e.keyCode == 76 || e.charactersIgnoringModifiers == "s" { onSave?(); return true }
            if e.charactersIgnoringModifiers == "b" { onFormat?(.bold); return true }
            if e.charactersIgnoringModifiers == "i" { onFormat?(.italic); return true }
        }
        return super.performKeyEquivalent(with: e)
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    /// A change that goes through the undo stack.
    func apply(_ e: TextEdit) {
        guard shouldChangeText(in: e.range, replacementString: e.replacement) else { return }
        replaceCharacters(in: e.range, with: e.replacement)
        didChangeText()
        setSelectedRange(e.selection)
    }
}

final class DescriptionEditor: Card, NSTextViewDelegate {
    enum Phase: Equatable {
        case editing
        case saving
        case conflict(DescriptionConflict)
        case unchecked(String)
        case failed(String)
    }

    /// Uploads a file. `done` gets the attachment id.
    typealias Attach = (_ name: String, _ mime: String, _ data: Data, _ done: @escaping (Result<String, ProviderError>) -> Void) -> Void

    private(set) var draft: DescriptionDrafts.Draft
    let block: String?
    private let tracker: String
    private let resolveImages: (String, @escaping (String) -> Void) -> Void
    var attach: Attach? { didSet { configurePaste() } }

    var phase = Phase.editing { didSet { if phase != oldValue { refresh() } } }
    var onChange: ((DescriptionDrafts.Draft) -> Void)?
    var onSave: ((_ force: Bool) -> Void)?
    var onCancel: (() -> Void)?
    var onTakeTheirs: ((DescriptionConflict) -> Void)?

    private let text = DescriptionTextView()
    private let scroll = NSScrollView()
    private var scrollHeight: NSLayoutConstraint!
    private let preview = MarkdownView(width: 300)
    private let previewScroll = NSScrollView()
    private var previewPane: Box!
    private var editorPane: Box!
    private let panes = NSStackView(h: [], spacing: 10, align: .top)
    private var equalHeight: NSLayoutConstraint?
    private let banners = NSStackView(v: [], spacing: 8)
    private let count = NSTextField.text("", size: 12, color: Palette.dim)
    private let note = NSTextField.text("", size: 12, color: Palette.warn)
    private let cancel = ActionButton("Cancel (esc)")
    private let save = ActionButton("Save (⌘S)", style: .primary)
    private var segmented: Segmented?
    private var previewWork: DispatchWorkItem?
    private var uploads = 0

    private final class Owner { weak var editor: DescriptionEditor? }

    init(draft: DescriptionDrafts.Draft, block: String?, tracker: String,
         resolveImages: @escaping (String, @escaping (String) -> Void) -> Void) {
        self.draft = draft
        self.block = block
        self.tracker = tracker
        self.resolveImages = resolveImages
        let owner = Owner()
        let seg = Segmented(["Write", "Write + Preview"], selected: draft.preview ? 1 : 0, label: "Editor layout") { owner.editor?.setPreview($0 == 1) }
        super.init(title: "Description",
                   trailing: [NSTextField.text("Editing · Markdown", size: 12, color: Palette.dim), seg], spacing: 10)
        owner.editor = self
        segmented = seg
        build()
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Build

    private func build() {
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = true
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textColor = Palette.fg
        text.insertionPointColor = Palette.fg
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.string = draft.text
        text.delegate = self
        text.setAccessibilityLabel("Description, Markdown")
        text.onSave = { [weak self] in self?.requestSave(force: false) }
        text.onCancel = { [weak self] in self?.onCancel?() }
        text.onFormat = { [weak self] in self?.format($0) }
        text.onFile = nil
        text.setSelectedRange(NSRange(location: (draft.text as NSString).length, length: 0))
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scrollHeight = scroll.heightAnchor.constraint(equalToConstant: 200)
        scrollHeight.isActive = true

        let bar = formatBar()
        let editorStack = NSStackView(v: [bar, scroll], spacing: 0)
        editorStack.alignment = .width
        editorPane = Box(fill: Palette.raise, border: Palette.line, radius: 8)
        pin(editorStack, in: editorPane)

        let label = NSTextField.text("Preview", size: 11, weight: .semibold, color: Palette.dim)
        preview.translatesAutoresizingMaskIntoConstraints = true
        preview.autoresizingMask = [.width]
        preview.onHeight = { [weak self] h in self?.fitPreview(h) }
        previewScroll.documentView = preview
        previewScroll.drawsBackground = false
        previewScroll.hasVerticalScroller = true
        previewScroll.autohidesScrollers = true
        previewScroll.translatesAutoresizingMaskIntoConstraints = false
        previewScroll.setAccessibilityLabel("Preview")
        let previewStack = NSStackView(v: [label, previewScroll], spacing: 6)
        previewStack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        previewStack.alignment = .width
        previewPane = Box(fill: Palette.panel, border: Palette.line, radius: 8)
        pin(previewStack, in: previewPane)

        panes.distribution = .fillEqually
        panes.addArrangedSubview(editorPane)

        banners.setAccessibilityRole(.group)

        let blockRow: NSView? = block == nil ? nil : LockedBlockRow()
        cancel.onClick = { [weak self] in self?.onCancel?() }
        cancel.toolTip = "Cancel the edit. OverSire keeps no draft after Cancel."
        save.onClick = { [weak self] in self?.requestSave(force: false) }
        save.toolTip = "Save the description (⌘S or ⌘↩)"
        note.isHidden = true
        let hint = NSTextField.text("· draft kept if you leave the page", size: 12, color: Palette.dim)
        let foot = NSStackView(h: [count, hint, note, Spacer(), cancel, save], spacing: 8)

        add(banners)
        add(panes)
        if let blockRow { add(blockRow) }
        add(foot)
        if draft.preview { showPreview(true) }
    }

    private func pin(_ v: NSView, in box: Box) {
        box.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: box.leadingAnchor), v.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            v.topAnchor.constraint(equalTo: box.topAnchor), v.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
    }

    private func formatBar() -> NSView {
        let symbols: [MarkdownFormat: String] = [.bold: "bold", .italic: "italic", .code: "chevron.left.forwardslash.chevron.right",
                                                 .link: "link", .heading: "textformat.size", .list: "list.bullet", .checklist: "checklist"]
        func button(_ f: MarkdownFormat) -> NSView {
            let b = ActionButton("", symbol: symbols[f], style: .ghost) { [weak self] in self?.format(f) }
            b.toolTip = f.shortcut.map { "\(f.label) (\($0))" } ?? f.label
            b.setAccessibilityLabel(f.label)
            b.refusesFirstResponder = true
            return b
        }
        let inline = [MarkdownFormat.bold, .italic, .code, .link].map(button)
        let lines = [MarkdownFormat.heading, .list, .checklist].map(button)
        let sep = NSView()
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.wantsLayer = true
        sep.layer?.backgroundColor = Palette.line.cgColor
        sep.widthAnchor.constraint(equalToConstant: 1).isActive = true
        sep.heightAnchor.constraint(equalToConstant: 14).isActive = true
        pasteHint.isHidden = true
        let bar = NSStackView(h: inline + [sep] + lines + [Spacer(), pasteHint], spacing: 4)
        bar.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 10)
        bar.setAccessibilityRole(.toolbar)
        bar.setAccessibilityLabel("Format")
        return bar
    }

    private let pasteHint = NSTextField.text("Paste an image to attach it", size: 11.5, color: Palette.dim)

    private func configurePaste() {
        text.onFile = attach == nil ? nil : { [weak self] in self?.paste($0) }
        pasteHint.isHidden = attach == nil
    }

    // MARK: Focus and size

    func focus() { window?.makeFirstResponder(text) }

    /// The view that takes the keyboard. The page checks it for the shortcuts.
    var textView: NSTextView { text }

    override func layout() {
        super.layout()
        fit()
    }

    private func fit() {
        guard let lm = text.layoutManager, let tc = text.textContainer else { return }
        lm.ensureLayout(for: tc)
        let h = min(480, max(180, ceil(lm.usedRect(for: tc).height) + text.textContainerInset.height * 2 + 30))
        if abs(h - scrollHeight.constant) > 1 { scrollHeight.constant = h }
    }

    private func fitPreview(_ h: CGFloat) {
        let w = previewScroll.contentSize.width
        preview.frame = NSRect(x: 0, y: 0, width: w, height: max(h, previewScroll.contentSize.height))
    }

    // MARK: Text

    func textDidChange(_ n: Notification) {
        draft.text = text.string
        if phase != .editing && phase != .saving { phase = .editing }
        update()
        onChange?(draft)
        fit()
        schedulePreview()
    }

    private func format(_ f: MarkdownFormat) {
        guard phase != .saving else { return }
        text.apply(f.edit(text.string, selection: text.selectedRange()))
        window?.makeFirstResponder(text)
    }

    // MARK: Preview

    private func setPreview(_ on: Bool) {
        draft.preview = on
        showPreview(on)
        onChange?(draft)
        window?.makeFirstResponder(text)
    }

    private func showPreview(_ on: Bool) {
        if on, previewPane.superview == nil {
            panes.addArrangedSubview(previewPane)
            let c = previewPane.heightAnchor.constraint(equalTo: editorPane.heightAnchor)
            c.isActive = true
            equalHeight = c
            schedulePreview(now: true)
        } else if !on, previewPane.superview != nil {
            equalHeight?.isActive = false
            equalHeight = nil
            panes.removeArrangedSubview(previewPane)
            previewPane.removeFromSuperview()
        }
        segmented?.selectedSegment = on ? 1 : 0
    }

    private func schedulePreview(now: Bool = false) {
        guard draft.preview else { return }
        previewWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let t = self.draft.text
            self.resolveImages(t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "_Nothing to preview yet._" : t) { [weak self] out in self?.preview.show(out, mode: .rendered) }
        }
        previewWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (now ? 0 : 0.25), execute: w)
    }

    // MARK: Images

    private func paste(_ f: PastedFile) {
        guard let attach, phase != .saving else { return }
        guard f.data.count <= ItemActions.maxAttachBytes else {
            say("The image has \((f.data.count + (1 << 20) - 1) >> 20) MB. The limit is \(ItemActions.maxAttachBytes >> 20) MB.")
            return
        }
        var name = f.name ?? PastedImage.name(at: Date())
        if text.string.contains(PastedImage.placeholder(name)) {
            uploads += 1
            let ns = name as NSString
            name = "\(ns.deletingPathExtension)-\(uploads + 1).\(ns.pathExtension)"
        }
        let holder = PastedImage.placeholder(name)
        let at = text.selectedRange()
        text.apply(TextEdit(range: at, replacement: holder, selection: NSRange(location: at.location + (holder as NSString).length, length: 0)))
        say("Uploading \(name)…", warn: false)
        attach(name, f.mime, f.data) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let id):
                if let e = PastedImage.resolve(self.text.string, placeholder: holder, with: PastedImage.markdown(name: name, id: id)) { self.text.apply(e) }
                self.say(nil)
            case .failure(let e):
                if let rm = PastedImage.resolve(self.text.string, placeholder: holder, with: "") { self.text.apply(rm) }
                self.say("Could not upload \(name): \(e.message)")
            }
        }
    }

    private func say(_ s: String?, warn: Bool = true) {
        note.stringValue = s ?? ""
        note.textColor = warn ? Palette.warn : Palette.dim
        note.isHidden = s == nil
        if let s, warn { NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: s]) }
    }

    // MARK: Save

    private func requestSave(force: Bool) {
        guard phase != .saving else { return }
        onSave?(force)
    }

    private func update() {
        count.stringValue = EditCount.text(from: draft.base, to: draft.text)
        switch phase {
        case .saving:
            save.title = "Saving…"
            save.isEnabled = false
            cancel.isEnabled = false
        case .conflict:
            save.title = "Save (⌘S)"
            save.isEnabled = false
            cancel.isEnabled = true
        default:
            save.title = "Save (⌘S)"
            save.isEnabled = draft.text != draft.base
            cancel.isEnabled = true
        }
        text.isEditable = phase != .saving
    }

    private func refresh() {
        update()
        banners.clear()
        switch phase {
        case .editing, .saving: break
        case .conflict(let c): banners.addFull(conflictBanner(c))
        case .unchecked(let why):
            banners.addFull(banner(bad: false, "OverSire could not check \(tracker) for changes: \(why)",
                                   detail: "You can save anyway. The save replaces the text in \(tracker) with yours.",
                                   buttons: [ActionButton("Save anyway", style: .primary) { [weak self] in self?.requestSave(force: true) },
                                             ActionButton("Try again") { [weak self] in self?.requestSave(force: false) }]))
        case .failed(let why):
            banners.addFull(banner(bad: true, "The save failed: \(why)", detail: "Your text stays here. Try again when the problem is gone.",
                                   buttons: [ActionButton("Try again", style: .primary) { [weak self] in self?.requestSave(force: false) }]))
        }
        banners.isHidden = banners.arrangedSubviews.isEmpty
    }

    // MARK: Banners

    private func conflictBanner(_ c: DescriptionConflict) -> NSView {
        var who = "Changed in \(tracker) after you started."
        if let by = c.current.by, !by.isEmpty {
            who += " \(by) saved a new version" + (c.current.at.map { " \(relativeTime($0))." } ?? ".")
        } else if let at = c.current.at {
            who += " Saved \(relativeTime(at))."
        }
        let n = c.diff.count + c.more
        var views: [NSView] = c.diff.map { l in
            NSTextField.text(l.marked, size: 11.5, color: l.kind == .added ? Palette.ok : Palette.bad, mono: true)
        }
        if c.more > 0 { views.append(NSTextField.text("… and \(c.more) more line\(c.more == 1 ? "" : "s")", size: 11.5, color: Palette.dim)) }
        let diff = Box(fill: Palette.raise, border: Palette.line, radius: 6)
        let lines = NSStackView(v: views, spacing: 2)
        lines.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        pin(lines, in: diff)
        let legend = n == 0 ? "The two texts differ only in space." : "− is a line in your text. + is a line in their text."
        return banner(bad: false, who, detail: "Your text and their text differ in \(n) line\(n == 1 ? "" : "s"). Pick the version to keep. OverSire does not merge them. \(legend)",
                      extra: n == 0 ? nil : diff,
                      buttons: [ActionButton("Save my version", style: .primary) { [weak self] in self?.requestSave(force: true) },
                                ActionButton("Take their version") { [weak self] in self?.onTakeTheirs?(c) }])
    }

    private func banner(bad: Bool, _ title: String, detail: String, extra: NSView? = nil, buttons: [NSView]) -> NSView {
        let color = bad ? Palette.bad : Palette.warn
        let box = Box(fill: Palette.raise, border: color, radius: 8)
        let head = NSStackView(h: [Glyph(bad ? "xmark.octagon.fill" : "exclamationmark.triangle.fill", color: color, size: 13,
                                         label: bad ? "Error" : "Warning"),
                                   NSTextField.text(title, size: 12.5, weight: .semibold, lines: 3)], spacing: 8, align: .top)
        let body = NSTextField.text(detail, size: 12, color: Palette.mut, lines: 4)
        var rows: [NSView] = [head, body]
        if let extra { rows.append(extra) }
        rows.append(NSStackView(h: buttons + [Spacer()], spacing: 8))
        let v = NSStackView(v: rows, spacing: 8)
        v.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        pin(v, in: box)
        for r in rows { r.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -24).isActive = true }
        box.setAccessibilityRole(.group)
        box.setAccessibilityLabel(title)
        DispatchQueue.main.async { NSAccessibility.post(element: box, notification: .announcementRequested, userInfo: [.announcement: title]) }
        return box
    }
}

/// The line that says the OverSire block is not in the text. Read mode and the editor show it.
final class LockedBlockRow: Box {
    init() {
        super.init(fill: Palette.panel, border: Palette.line, radius: 8)
        let line = NSTextField.text("OverSire block · OverSire updates this part. The editor does not change it.", size: 12, color: Palette.mut)
        let s = NSStackView(h: [Glyph("lock.fill", color: Palette.dim, size: 11, label: "Locked"), line, Spacer()], spacing: 8)
        s.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 10)
        addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: leadingAnchor), s.trailingAnchor.constraint(equalTo: trailingAnchor),
            s.topAnchor.constraint(equalTo: topAnchor), s.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("OverSire block. OverSire updates this part. The editor does not change it.")
    }
    required init?(coder: NSCoder) { fatalError() }
}

// ─── The title ───────────────────────────────────────────────────────────────

/// A title that looks like a label. A click or Return edits it in place. Return or a click away saves. Esc restores.
final class TitleField: NSTextField, NSTextFieldDelegate {
    private let original: String
    private let onCommit: (String) -> Void
    private var editing = false

    init(_ title: String, size: CGFloat = 22, enabled: Bool = true, onCommit: @escaping (String) -> Void) {
        original = title
        self.onCommit = onCommit
        super.init(frame: .zero)
        stringValue = title
        font = .systemFont(ofSize: size, weight: .semibold)
        textColor = Palette.fg
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        maximumNumberOfLines = 3
        lineBreakMode = .byTruncatingTail
        cell?.wraps = true
        cell?.truncatesLastVisibleLine = true
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        preferredMaxLayoutWidth = 0
        delegate = self
        focusRingType = .exterior
        canEdit = enabled
        if enabled {
            toolTip = "Click to edit the title"
            setAccessibilityLabel("Title. Press Return to edit")
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private var canEdit = true

    override var acceptsFirstResponder: Bool { editing ? super.acceptsFirstResponder : canEdit }
    override func resetCursorRects() { if canEdit && !editing { addCursorRect(bounds, cursor: .iBeam) } }

    override func mouseDown(with e: NSEvent) {
        if canEdit && !editing { begin() } else { super.mouseDown(with: e) }
    }

    override func keyDown(with e: NSEvent) {
        if canEdit && !editing, [36, 76, 49].contains(e.keyCode) { begin() } else { super.keyDown(with: e) }
    }

    func begin() {
        guard canEdit, !editing else { return }
        editing = true
        isEditable = true
        isSelectable = true
        isBezeled = true
        bezelStyle = .squareBezel
        drawsBackground = true
        backgroundColor = Palette.raise
        window?.makeFirstResponder(self)
        currentEditor()?.selectAll(nil)
    }

    private func finish(save: Bool) {
        guard editing else { return }
        editing = false
        let typed = stringValue
        isEditable = false
        isSelectable = false
        isBezeled = false
        isBordered = false
        drawsBackground = false
        if save, let t = TitleEdit.normalized(typed, old: original) {
            stringValue = t
            onCommit(t)
        } else {
            stringValue = original
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            finish(save: true)
            window?.makeFirstResponder(nil)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finish(save: false)
            window?.makeFirstResponder(nil)
            return true
        default: return false
        }
    }

    func controlTextDidEndEditing(_ n: Notification) { finish(save: true) }
}
