import Foundation

/// The data of the app calls project.runbooks and project.setRunbooks (app-call.json ProjectRunbooks): the runbooks of a project.
/// plan and ship are runbook ids: the runbook that plans an item and the runbook that ships it. Nil: the app has no such runbook.
/// noSpec is the rule for an item with no spec: `plan` (plan it first) or `hold`.
/// agent is the agent of one session of the project. Nil: the default agent of the app.
public struct ProjectRunbooks: Codable, Hashable, Sendable {
    public var project: String
    public var plan: String?
    public var ship: String?
    /// `plan` or `hold`.
    public var noSpec: String
    public var agent: String?

    public init(project: String, plan: String? = nil, ship: String? = nil, noSpec: String, agent: String? = nil) {
        self.project = project
        self.plan = plan
        self.ship = ship
        self.noSpec = noSpec
        self.agent = agent
    }
}
