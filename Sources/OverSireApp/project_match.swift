import Foundation
import OverSireCore

/// Finds the project of a folder or an item key, for the CLI (`project.review`). Only the app knows the workspace folders.
enum ProjectMatch {
    /// The explicit project, else the project of the key, else the project with the longest workspace folder that holds a dir.
    /// Two projects with the same folder give nil.
    static func forReview(project: String?, key: String?, dirs: [String], config: ProjectsConfig, projects: [ProjectSummary]) -> ProjectSummary? {
        if let project, !project.isEmpty { return projects.first { $0.identifier.caseInsensitiveCompare(project) == .orderedSame } }
        if let key, !key.isEmpty {
            let ident = key.contains("-") ? key.split(separator: "-").dropLast().joined(separator: "-") : key
            if let p = projects.first(where: { $0.identifier.caseInsensitiveCompare(ident) == .orderedSame }) { return p }
        }
        let dirs = dirs.map(normal)
        var best: (length: Int, found: [ProjectSummary]) = (0, [])
        for p in projects {
            guard let root = config.orcaRoot(p).map(normal), !root.isEmpty, dirs.contains(where: { holds(root, $0) }) else { continue }
            if root.count > best.length { best = (root.count, [p]) } else if root.count == best.length { best.found.append(p) }
        }
        return best.found.count == 1 ? best.found[0] : nil
    }

    private static func normal(_ path: String) -> String {
        let p = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardized.path
        return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
    }

    private static func holds(_ root: String, _ dir: String) -> Bool { dir == root || dir.hasPrefix(root == "/" ? "/" : root + "/") }
}
