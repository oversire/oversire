import Foundation
import OverSireCore

enum LinksChangeError: Error, Equatable {
    case invalid(String)
    case notALink(String, have: [String])
    case setWithAddOrRemove
    case rootNotAbsolute(String)
}

/// A change of the Links card. The `project.setLinks` call uses it.
struct LinksChange {
    var add: [String] = []
    var remove: [String] = []
    /// Replaces all GitHub links.
    var set: [String]?
    /// `.some(nil)` clears the root.
    var root: String??
    /// `.some(nil)` clears the template.
    var branchTemplate: String??

    var isEmpty: Bool { add.isEmpty && remove.isEmpty && set == nil && root == nil && branchTemplate == nil }

    /// Applies the change. Gives the changed fields of "github", "orcaRoot" and "branchTemplate". Throws before it changes anything.
    func apply(to s: inout ProjectLocalSettings, project p: ProjectSummary, config: inout ProjectsConfig) throws -> [String] {
        if set != nil && !(add.isEmpty && remove.isEmpty) { throw LinksChangeError.setWithAddOrRemove }
        func clean(_ list: [String]) throws -> [String] {
            var out: [String] = []
            for x in list {
                guard let n = ProjectLinks.normalize(x) else { throw LinksChangeError.invalid(x) }
                if !out.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) { out.append(n) }
            }
            return out
        }
        var github = s.github
        if let set {
            github = try clean(set)
        } else {
            for x in try clean(remove) {
                guard github.contains(where: { $0.caseInsensitiveCompare(x) == .orderedSame }) else { throw LinksChangeError.notALink(x, have: s.github) }
                github.removeAll { $0.caseInsensitiveCompare(x) == .orderedSame }
            }
            for x in try clean(add) where !github.contains(where: { $0.caseInsensitiveCompare(x) == .orderedSame }) { github.append(x) }
        }
        var newRoot = config.orcaRoot(p)
        if let root {
            newRoot = nil
            if let r = root?.trimmingCharacters(in: .whitespaces), !r.isEmpty {
                guard r.hasPrefix("/") || r.hasPrefix("~") else { throw LinksChangeError.rootNotAbsolute(r) }
                newRoot = r.count > 1 && r.hasSuffix("/") ? String(r.dropLast()) : r
            }
        }
        var out: [String] = []
        if github != s.github { s.github = github; out.append("github") }
        if newRoot != config.orcaRoot(p) {
            s.orcaRoot = newRoot
            config.setOrcaRoot(p, newRoot)
            out.append("orcaRoot")
        }
        if let branchTemplate {
            let t = branchTemplate?.trimmingCharacters(in: .whitespaces)
            let v = t?.isEmpty == false ? t : nil
            if v != s.branchTemplate { s.branchTemplate = v; out.append("branchTemplate") }
        }
        return out
    }

    /// Saves the change in the config and writes the `project.settings_changed` row. Gives the changed fields.
    @discardableResult
    func save(project p: ProjectSummary, events: EventDesk, actor: EventActor) throws -> [String] {
        var cfg = PROJECTS_CFG
        var l = cfg.local(p.identifier)
        let fields = try apply(to: &l, project: p, config: &cfg)
        guard !fields.isEmpty else { return [] }
        cfg.setLocal(p.identifier, l)
        PROJECTS_CFG = cfg
        saveConfig()
        ChangeBus.shared.post(.config())
        events.action(.projectSettingsChanged, item: nil, project: p.identifier, verb: "settings",
                      "Settings of \(p.identifier) changed: \(fields.joined(separator: ", "))",
                      payload: ["project": .string(p.identifier), "fields": .array(fields.map(JSONValue.string))],
                      actorType: actor.type, actor: actor.name, via: actor.via)
        return fields
    }
}

extension ProjectsConfig {
    /// The Links card of a project, as the `project.links` call gives it.
    func links(of p: ProjectSummary, files: ReviewFiles = .live) -> ProjectLinks {
        let l = local(p.identifier)
        let repos = review(of: p, files: files).repos.compactMap(\.repo)
        return ProjectLinks(project: p.identifier, github: l.github, root: orcaRoot(p), branchTemplate: l.branchTemplate,
                            missing: repos.filter { !ProjectLinks.covers(l.github, repo: $0) })
    }
}

extension ProjectLinks {
    /// The text of the `project.links` and `project.setLinks` results.
    var line: String {
        var s = "\(project) links: \(github.isEmpty ? "none" : github.joined(separator: ", "))."
        if let root { s += " Workspace: \(root)." }
        if !missing.isEmpty { s += " Not linked: \(missing.joined(separator: ", "))." }
        return s
    }
}
