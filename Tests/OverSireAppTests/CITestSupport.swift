import Foundation
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

extension Job {
    static func sample(_ id: String, name: String = "build", status: String = "completed", conclusion: String? = "success") -> Job {
        Job(id: id, name: name, status: status, conclusion: conclusion, url: "https://github.com/o/r/actions/runs/1/job/\(id)",
            startedAt: nil, completedAt: nil, runnerName: nil, steps: nil)
    }
}

extension Run {
    /// A run with the time stamp `updated` and an attempt.
    static func ci(_ id: Int, status: String = "completed", conclusion: String? = "success", updated: String = "2026-11-15T10:00:00Z", attempt: Int? = nil, sha: String? = nil) -> Run {
        var r = Run(id: "\(id)", name: "CI", displayTitle: "Run \(id)", status: status, conclusion: conclusion, headBranch: "main", headSha: sha ?? "abc\(id)",
                    event: "push", url: "https://github.com/o/r/actions/runs/\(id)", updatedAt: updated, createdAt: updated, startedAt: updated,
                    number: id, workflowName: "CI", actorLogin: nil)
        r.attempt = attempt
        return r
    }
}
