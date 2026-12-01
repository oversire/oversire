import Foundation
import OverSireCore

// ─── Description editing, without views ──────────────────────────────────────
// The text rules of the description editor (OVERSIRE-612). The views are in description_editor.swift.

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    var withoutTrailingSpace: String {
        guard let end = lastIndex(where: { !$0.isWhitespace && !$0.isNewline }) else { return "" }
        return String(self[...end])
    }

    var trailingSpace: String { String(dropFirst(withoutTrailingSpace.count)) }
}

// MARK: Text and block

/// A body split into the text that the user edits and the OverSire block that the editor never shows.
struct DescriptionParts: Equatable, Sendable {
    let text: String
    let block: String?
    /// The space between the text and the block.
    let gap: String

    /// The last start marker and the next end marker, each alone on its line. Text after the block joins the text before it.
    static func split(_ body: String) -> DescriptionParts {
        var lines: [(text: Substring, start: String.Index, end: String.Index)] = []
        var at = body.startIndex
        while true {
            let nl = body[at...].firstIndex(where: \.isNewline)
            let end = nl ?? body.endIndex
            lines.append((body[at..<end], at, end))
            guard let nl else { break }
            at = body.index(after: nl)
        }
        for (start, end) in OverSireBlock.markers {
            guard let s = lines.lastIndex(where: { String($0.text).trimmed == start }),
                  let e = lines[(s + 1)...].firstIndex(where: { String($0.text).trimmed == end }) else { continue }
            let before = String(body[..<lines[s].start])
            let after = String(body[lines[e].end...])
            var text = before.withoutTrailingSpace
            let rest = after.trimmed
            if !rest.isEmpty { text += (text.isEmpty ? "" : "\n\n") + rest }
            let block = String(body[lines[s].start..<(rest.isEmpty ? body.endIndex : lines[e].end)])
            return DescriptionParts(text: text, block: block, gap: before.withoutTrailingSpace.isEmpty ? "" : before.trailingSpace)
        }
        return DescriptionParts(text: body, block: nil, gap: "")
    }

    /// The new text, then the same gap and the same block, byte for byte.
    func joined(_ text: String) -> String {
        guard let block else { return text }
        let t = text.withoutTrailingSpace
        return t.isEmpty ? block : t + (gap.isEmpty ? "\n\n" : gap) + block
    }
}

// MARK: Format

/// A change of the text, in UTF-16 units as NSTextView counts them. `selection` is in the new text.
struct TextEdit: Equatable {
    let range: NSRange
    let replacement: String
    let selection: NSRange
}

enum MarkdownFormat: CaseIterable {
    case bold, italic, code, link, heading, list, checklist

    var label: String {
        switch self {
        case .bold: return "Bold"
        case .italic: return "Italic"
        case .code: return "Code"
        case .link: return "Link"
        case .heading: return "Heading"
        case .list: return "List"
        case .checklist: return "Checklist"
        }
    }

    var shortcut: String? {
        switch self {
        case .bold: return "⌘B"
        case .italic: return "⌘I"
        default: return nil
        }
    }

    static let placeholder = "text"

    func edit(_ text: String, selection: NSRange) -> TextEdit {
        let ns = text as NSString
        let sel = NSRange(location: min(selection.location, ns.length), length: min(selection.length, max(0, ns.length - selection.location)))
        switch self {
        case .bold: return Self.wrap(ns, sel, "**")
        case .italic: return Self.wrap(ns, sel, "_")
        case .code: return ns.substring(with: sel).contains("\n") ? Self.fence(ns, sel) : Self.wrap(ns, sel, "`")
        case .link: return Self.link(ns, sel)
        case .heading: return Self.lines(ns, sel, prefix: "## ", has: { $0.hasPrefix("## ") })
        case .list: return Self.lines(ns, sel, prefix: "- ", has: { $0.hasPrefix("- ") && !Self.isTask($0) })
        case .checklist: return Self.lines(ns, sel, prefix: "- [ ] ", has: Self.isTask)
        }
    }

    private static func isTask(_ line: String) -> Bool { line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") }

    private static func wrap(_ ns: NSString, _ sel: NSRange, _ mark: String) -> TextEdit {
        let m = mark.utf16.count
        let chosen = ns.substring(with: sel)
        if chosen.count >= 2 * mark.count, chosen.hasPrefix(mark), chosen.hasSuffix(mark) {
            let inner = String(chosen.dropFirst(mark.count).dropLast(mark.count))
            return TextEdit(range: sel, replacement: inner, selection: NSRange(location: sel.location, length: inner.utf16.count))
        }
        if sel.location >= m, NSMaxRange(sel) + m <= ns.length,
           ns.substring(with: NSRange(location: sel.location - m, length: m)) == mark,
           ns.substring(with: NSRange(location: NSMaxRange(sel), length: m)) == mark {
            return TextEdit(range: NSRange(location: sel.location - m, length: sel.length + 2 * m), replacement: chosen,
                            selection: NSRange(location: sel.location - m, length: sel.length))
        }
        let body = chosen.isEmpty ? placeholder : chosen
        return TextEdit(range: sel, replacement: mark + body + mark, selection: NSRange(location: sel.location + m, length: body.utf16.count))
    }

    private static func fence(_ ns: NSString, _ sel: NSRange) -> TextEdit {
        let chosen = ns.substring(with: sel)
        if chosen.hasPrefix("```\n"), chosen.hasSuffix("\n```"), chosen.count >= 8 {
            let inner = String(chosen.dropFirst(4).dropLast(4))
            return TextEdit(range: sel, replacement: inner, selection: NSRange(location: sel.location, length: inner.utf16.count))
        }
        let out = "```\n" + chosen + "\n```"
        return TextEdit(range: sel, replacement: out, selection: NSRange(location: sel.location, length: out.utf16.count))
    }

    private static func link(_ ns: NSString, _ sel: NSRange) -> TextEdit {
        let chosen = ns.substring(with: sel)
        if chosen.hasPrefix("http://") || chosen.hasPrefix("https://") {
            return TextEdit(range: sel, replacement: "[link](\(chosen))", selection: NSRange(location: sel.location + 1, length: 4))
        }
        let label = chosen.isEmpty ? placeholder : chosen
        let url = "https://"
        return TextEdit(range: sel, replacement: "[\(label)](\(url))",
                        selection: NSRange(location: sel.location + label.utf16.count + 3, length: url.utf16.count))
    }

    /// Adds the prefix to each line of the selection, or removes it when each line has it.
    private static func lines(_ ns: NSString, _ sel: NSRange, prefix: String, has: (String) -> Bool) -> TextEdit {
        var range = ns.lineRange(for: sel)
        let trailing = range.length > 0 && ns.substring(with: NSRange(location: NSMaxRange(range) - 1, length: 1)) == "\n"
        if trailing { range.length -= 1 }
        let old = ns.substring(with: range).components(separatedBy: "\n")
        let filled = old.filter { !$0.trimmed.isEmpty }
        let remove = !filled.isEmpty && filled.allSatisfy(has)
        let new = old.map { line -> String in
            if remove { return has(line) ? stripped(line, prefix: prefix) : line }
            let skip = (line.trimmed.isEmpty && old.count > 1) || has(line)
            return skip ? line : prefix + line
        }
        let out = new.joined(separator: "\n")
        let delta = out.utf16.count - ns.substring(with: range).utf16.count
        let selection = sel.length == 0
            ? NSRange(location: max(range.location, sel.location + delta), length: 0)
            : NSRange(location: range.location, length: out.utf16.count)
        return TextEdit(range: range, replacement: out, selection: selection)
    }

    private static func stripped(_ line: String, prefix: String) -> String {
        if prefix == "- [ ] ", line.hasPrefix("- [x] ") { return String(line.dropFirst(6)) }
        return String(line.dropFirst(prefix.count))
    }
}

// MARK: Pasted image

enum PastedImage {
    /// "pasted-20260512-141530.png", in the local time.
    static func name(at date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "pasted-%04d%02d%02d-%02d%02d%02d.png", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    static func placeholder(_ name: String) -> String { "![Uploading \(name)…]()" }

    /// The Markdown of an uploaded file. The tracker turns the id into its own image link.
    static func markdown(name: String, id: String) -> String {
        "![\(name.replacingOccurrences(of: "]", with: ""))](\(id))"
    }

    /// Replaces the placeholder. Nil when the user deleted it.
    static func resolve(_ text: String, placeholder: String, with markdown: String) -> TextEdit? {
        let r = (text as NSString).range(of: placeholder)
        guard r.location != NSNotFound else { return nil }
        return TextEdit(range: r, replacement: markdown, selection: NSRange(location: r.location + markdown.utf16.count, length: 0))
    }
}

// MARK: Diff and count

struct EditDiffLine: Equatable {
    enum Kind { case added, removed }
    let kind: Kind
    let text: String

    var marked: String { (kind == .added ? "+ " : "− ") + text }
}

enum DescriptionDiff {
    /// The changed lines from `old` to `new`, at most `limit`. `more` counts the rest.
    static func lines(from old: String, to new: String, limit: Int = 6) -> (lines: [EditDiffLine], more: Int) {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        let diff = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var out: [EditDiffLine] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) {
                out.append(EditDiffLine(kind: .removed, text: a[i])); i += 1
            } else if j < b.count, inserted.contains(j) {
                out.append(EditDiffLine(kind: .added, text: b[j])); j += 1
            } else {
                i += 1; j += 1
            }
        }
        return (Array(out.prefix(limit)), max(0, out.count - limit))
    }
}

enum EditCount {
    private static let number: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        return f
    }()

    static func format(_ n: Int) -> String { number.string(from: NSNumber(value: n)) ?? "\(n)" }

    /// "4,441 → 4,512 characters (+71)", or "N characters · no changes".
    static func text(from old: String, to new: String) -> String {
        let a = old.count, b = new.count
        guard old != new else { return "\(format(b)) characters · no changes" }
        let d = b - a
        guard d != 0 else { return "\(format(a)) → \(format(b)) characters (changed)" }
        return "\(format(a)) → \(format(b)) characters (\(d > 0 ? "+" : "−")\(format(abs(d))))"
    }
}

// MARK: Title

enum TitleEdit {
    /// The title to save, or nil when it is empty or the same as `old`.
    static func normalized(_ typed: String, old: String) -> String? {
        let t = typed.components(separatedBy: .newlines).map { $0.trimmed }.filter { !$0.isEmpty }.joined(separator: " ")
        return t.isEmpty || t == old.trimmed ? nil : t
    }
}

// MARK: Drafts

/// Unsaved descriptions, in memory. A draft stays when the user leaves the page.
final class DescriptionDrafts {
    struct Draft: Equatable {
        var text: String
        let baseBody: String
        var preview = false
        let startedAt: Date

        /// The text of the base body, with no block.
        var base: String { DescriptionParts.split(baseBody).text }
    }

    private var drafts: [String: Draft] = [:]

    subscript(key: String) -> Draft? {
        get { drafts[key] }
        set { drafts[key] = newValue }
    }

    func drop(_ key: String) { drafts[key] = nil }

    static func key(item: String) -> String { item.uppercased() }
    static func key(intake id: String) -> String { "intake:\(id)" }
}

// MARK: Save

struct CurrentBody: Equatable {
    var body: String
    var by: String?
    var at: Date?
}

struct DescriptionConflict: Equatable {
    let current: CurrentBody
    let theirs: String
    /// From your text to their text.
    let diff: [EditDiffLine]
    let more: Int
}

enum SaveOutcome: Equatable {
    case saved
    case conflict(DescriptionConflict)
    case unchecked(String)
    case failed(String)
}

/// Saves a draft. It reads the body again first, so a change in the tracker does not go away without a choice.
struct DescriptionSaver {
    var read: (_ done: @escaping (Result<CurrentBody, ProviderError>) -> Void) -> Void
    /// Writes the body. `done` gets nil, or the reason of the failure.
    var write: (_ body: String, _ done: @escaping (String?) -> Void) -> Void

    /// `force` skips the read. `current` is the last body that the page knows, for the block of a forced save.
    func save(_ d: DescriptionDrafts.Draft, force: Bool, current: CurrentBody? = nil, done: @escaping (SaveOutcome) -> Void) {
        if force {
            put(d, over: current?.body ?? d.baseBody, done)
            return
        }
        read { r in
            switch r {
            case .failure(let e): done(.unchecked(e.message))
            case .success(let cur):
                let p = DescriptionParts.split(cur.body)
                if p.text.trimmed == d.text.trimmed { done(.saved); return }
                guard p.text.trimmed == d.base.trimmed else {
                    let diff = DescriptionDiff.lines(from: d.text, to: p.text)
                    done(.conflict(DescriptionConflict(current: cur, theirs: p.text, diff: diff.lines, more: diff.more)))
                    return
                }
                put(d, over: cur.body, done)
            }
        }
    }

    /// The text of the draft with the block of `body`.
    private func put(_ d: DescriptionDrafts.Draft, over body: String, _ done: @escaping (SaveOutcome) -> Void) {
        write(DescriptionParts.split(body).joined(d.text)) { done($0.map(SaveOutcome.failed) ?? .saved) }
    }
}
