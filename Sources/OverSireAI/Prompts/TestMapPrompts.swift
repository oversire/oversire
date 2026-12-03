import Foundation
import OverSireCore

/// The input and the reply of the test map prompt: an AI draft, or a check of the current map.
public enum TestMapPrompts {
    public typealias Mode = TestMapProposal.Mode

    /// The most outline characters that go into one prompt.
    public static let outlineBudget = 12_000

    public static func input(outline: TestMapOutline, current: TestMap?, graphs: [TestGraph], suspects: [TestSuspect], mode: Mode) -> AIInput {
        var ctx = ["mode": mode.rawValue, "ciCommands": (outline.ciCommands ?? []).joined(separator: "\n")]
        if let current, !current.suites.isEmpty { ctx["current"] = json(current.suites.map(Reply.Suite.init)) }
        ctx["graphs"] = graphs.map(graphText).joined(separator: "\n")
        ctx["suspects"] = suspects.map { "- \($0.suite) \($0.unit) failed in run \($0.run) on \(day($0.at))" }.joined(separator: "\n")
        return AIInput(text: outlineText(outline), context: ctx)
    }

    /// The paths that fit the budget. A cut outline ends with the file count of each folder.
    static func outlineText(_ o: TestMapOutline, budget: Int = outlineBudget) -> String {
        let all = o.paths.joined(separator: "\n")
        if all.count <= budget, o.truncated != true { return all }
        var tail = "\nMore files in these folders (folder: files):"
        for d in o.dirs where tail.count + d.dir.count + 12 <= budget / 4 { tail += "\n\(d.dir): \(d.files)" }
        var out = "", shown = 0
        for p in o.paths {
            guard out.count + p.count + 1 + tail.count <= budget else { break }
            out += (out.isEmpty ? "" : "\n") + p
            shown += 1
        }
        let hidden = o.paths.count - shown
        return out + (hidden > 0 ? "\n(\(hidden) more paths are not shown.)" : "\n(The list of paths is cut.)") + tail
    }

    static func graphText(_ g: TestGraph) -> String {
        let units = g.units.map { u in
            "- \(u.name): " + u.reads.map { $0.deep == true ? ($0.path.hasSuffix("/") ? $0.path : $0.path + "/") + "**" : $0.path }.joined(separator: ", ")
        }
        return (["Suite \(g.suite) (\(g.kind.rawValue)):"] + units).joined(separator: "\n")
    }

    /// Parses the reply into a proposal that follows the revision `base`.
    public static func parse(_ reply: String, base: Int, mode: Mode, engine: EngineID, at: Date) throws -> TestMapProposal {
        guard let obj = replyObject(reply), JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj) else { throw AIError.badReply("The reply is not a JSON object.") }
        let r: Reply
        do { r = try JSONDecoder().decode(Reply.self, from: data) } catch {
            throw AIError.badReply("The reply does not have the shape of a test map.")
        }
        var suites: [TestMapSuite] = []
        for s in r.suites {
            guard let kind = TestMapKind(rawValue: s.kind ?? "ai") else { throw AIError.badReply("Unknown suite kind \(s.kind ?? "").") }
            let root = s.root.flatMap { $0.isEmpty ? nil : $0 } ?? "."
            let units = try (s.units ?? []).map { u -> TestMapUnit in
                for g in u.globs { try check(g) }
                return TestMapUnit(name: u.name, globs: u.globs, args: u.args.flatMap { $0.isEmpty ? nil : $0 })
            }
            let names = Set(units.map(\.name))
            let rules = try (s.rules ?? []).map { rule -> TestMapRule in
                try check(rule.glob)
                guard let target = TestMapTarget(rawValue: rule.target) else { throw AIError.badReply("Unknown target \(rule.target) for \(rule.glob).") }
                let listed = rule.units ?? []
                if target == .units {
                    guard !listed.isEmpty else { throw AIError.badReply("The rule \(rule.glob) lists no units.") }
                    // An adapter suite gets its units from the graph, so only an AI suite can check the names.
                    if kind == .ai || kind == .manual, let bad = listed.first(where: { !names.contains($0) }) {
                        throw AIError.badReply("The rule \(rule.glob) names the unknown unit \(bad).")
                    }
                }
                return TestMapRule(glob: rule.glob, target: target, units: target == .units ? listed : nil, source: .ai,
                                   note: rule.note.flatMap { $0.isEmpty ? nil : $0 })
            }
            suites.append(TestMapSuite(id: "\(kind.rawValue):\(root)", kind: kind, root: root, command: s.command.flatMap { $0.isEmpty ? nil : $0 },
                                       units: units.isEmpty ? nil : units, rules: rules.isEmpty ? nil : rules))
        }
        guard !suites.isEmpty else { throw AIError.badReply("The reply has no suites.") }
        let notes = (r.notes ?? []).filter { !$0.isEmpty }
        return TestMapProposal(mode: mode, base: base, suites: suites, notes: notes.isEmpty ? nil : notes, engine: engine.rawValue, at: at)
    }

    /// A glob is a relative path with **, * and ?. "**" is a full segment. A glob that ends in / is a folder.
    static func check(_ glob: String) throws {
        let bad = glob.isEmpty || glob.hasPrefix("/") || glob.contains("//") || glob.rangeOfCharacter(from: CharacterSet(charactersIn: "[]{}!\\\n")) != nil
            || glob.split(separator: "/").contains { $0 == ".." || ($0.contains("**") && $0 != "**") }
        if bad { throw AIError.badReply("The glob \(glob) is not valid.") }
    }

    private static func day(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        return f.string(from: d)
    }

    private static func json<T: Encodable>(_ v: T) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// The reply shape. The current map goes into the prompt in the same shape.
    struct Reply: Codable {
        struct Unit: Codable {
            var name: String
            var globs: [String]
            var args: [String]?
        }
        struct Rule: Codable {
            var glob: String
            var target: String
            var units: [String]?
            var note: String?
        }
        struct Suite: Codable {
            var kind: String?
            var root: String?
            var command: [String]?
            var units: [Unit]?
            var rules: [Rule]?

            init(_ s: TestMapSuite) {
                kind = s.kind.rawValue
                root = s.root
                command = s.command
                units = s.units?.map { Unit(name: $0.name, globs: $0.globs, args: $0.args) }
                rules = s.rules?.map { Rule(glob: $0.glob, target: $0.target.rawValue, units: $0.units, note: $0.note) }
            }
        }
        var suites: [Suite]
        var notes: [String]?
    }
}
