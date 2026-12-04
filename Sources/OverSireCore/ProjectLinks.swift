import Foundation

/// The data of the app calls project.links and project.setLinks (app-call.json ProjectLinks).
public struct ProjectLinks: Codable, Hashable, Sendable {
    public var project: String
    /// "org" or "owner/repo".
    public var github: [String]
    /// The workspace folder (the Orca root).
    public var root: String?
    public var branchTemplate: String?
    /// The owner/name repos of the workspace folder that no link covers.
    public var missing: [String]

    public init(project: String, github: [String] = [], root: String? = nil, branchTemplate: String? = nil, missing: [String] = []) {
        self.project = project
        self.github = github
        self.root = root
        self.branchTemplate = branchTemplate
        self.missing = missing
    }

    private static let part = try! NSRegularExpression(pattern: "^[a-zA-Z0-9._-]+$")

    /// The clean text of an org or an owner/repo link. Nil when the text is not valid.
    public static func normalize(_ link: String) -> String? {
        let g = link.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = g.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ s in
            part.firstMatch(in: String(s), range: NSRange(location: 0, length: s.utf16.count)) != nil
        }) else { return nil }
        return g
    }

    /// True when a link is the repo or its owner. The compare ignores case.
    public static func covers(_ links: [String], repo: String) -> Bool {
        let owner = repo.split(separator: "/").first.map(String.init) ?? ""
        return links.contains { $0.caseInsensitiveCompare(repo) == .orderedSame || $0.caseInsensitiveCompare(owner) == .orderedSame }
    }
}
