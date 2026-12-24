import Foundation
import OverSireCore

extension UIShots {
    /// Sample answers of the daemon to `mirror.read`, for the two hooks of a shot.
    static func sampleRead(_ what: String, _ args: JSONValue) async throws -> JSONValue {
        if loading { try await Task.sleep(nanoseconds: 3_600_000_000_000) }
        func rows<T: Codable & Sendable>(_ v: T) throws -> JSONValue { try MirrorCodec.body(MirrorRows(rows: v)) }
        let at = Date().addingTimeInterval(-7200)
        let bug = StatusOption(id: "l1", name: "bug", color: "#D55E00")
        switch what {
        case "comments": return try rows([Comment(id: "c1", author: "Ada Lovelace", createdAt: at, url: "", body: "The sample comment. `go test` passes.")])
        case "timeline":
            return try rows([ActivityEntry(id: "a1", projectKey: "", itemId: "", change: .status(from: "Todo", to: "In Progress"), actor: "Ada Lovelace",
                                           text: "Todo → In Progress", url: "", at: at, unread: false)])
        case "options": return try rows(ItemOptions(labels: [bug], members: [StatusOption(id: "m1", name: "Ada Lovelace", color: "")]))
        case "labels": return try rows([bug])
        case "links": return try rows([URL(string: "https://github.com/oversire/cli/pull/12")!])
        case "attachments": return try rows([ItemAttachment]())
        case "intakeDetail": return try rows(IntakeDetail(sequence: nil, body: "The sample description of the intake item.", labels: ["bug"]))
        case "intakeDetails": return try rows([String: IntakeDetail]())
        case "intakeKeys": return try rows([String: Int]())
        case "images": return try rows(args["markdown"]?.string ?? "")
        case "relations":
            let keys = args["items"]?.array?.compactMap(\.string) ?? []
            return try rows(Dictionary(uniqueKeysWithValues: keys.map { ($0, [ItemRelation]()) }))
        case "projectSettings": return try rows(ProjectSettingsRead(settings: ProjectSettings(name: "OverSire", labels: [bug]), editable: [.name]))
        case "commitMessage": return try rows("Read the details from the daemon")
        case "jobs":
            return try rows([Job(id: "1", name: "test", status: "completed", conclusion: "failure", url: nil, startedAt: isoFmt.string(from: at),
                                 completedAt: isoFmt.string(from: at.addingTimeInterval(95)), runnerName: "mini-1", steps: nil)])
        case "failures": return try rows([Failure(job: "test", step: "go test ./...", messages: ["--- FAIL: TestMirrorRead"])])
        case "jobLog": return try rows("go test ./...\n--- FAIL: TestMirrorRead\nFAIL")
        default: throw ProviderError.notFound
        }
    }
}
