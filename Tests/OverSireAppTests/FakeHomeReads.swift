import OverSireCore
import OverSireTestKit
@testable import OverSireApp

/// The home daemon of a test: it answers `mirror.read` from the trackers of the store.
struct FakeHomeReads {
    weak var store: ProjectStore?
    let trackers: TrackerDirectory

    @MainActor func read(_ what: String, _ args: JSONValue) async throws -> JSONValue {
        guard let store else { throw ProviderError.notFound }
        func rows<T: Codable & Sendable>(_ v: T) throws -> JSONValue { try MirrorCodec.body(MirrorRows(rows: v)) }
        let name = args["item"]?.string ?? args["items"]?.array?.first?.string ?? ""
        let found = store.item(key: name) ?? store.item(name)
        let file = try args["ref"].map { try MirrorCodec.value(ItemRef.self, from: $0) }
        let project = args["project"]?.string.flatMap { store.snapshot($0) }?.summary.ref ?? found?.snap.summary.ref ?? file?.project
        guard let project, let t = trackers.tracker(project.workspace) else { throw ProviderError.notFound }
        let ref = found?.item.ref(in: project)
        switch what {
        case "labels": return try rows(try await (t as? any LabelManaging)?.labels(project) ?? [])
        case "links" where ref != nil: return try rows(try await (t as? any LinkManaging)?.links(ref!) ?? [])
        case "attachments" where file != nil: return try rows(try await (t as? any AttachmentReading)?.attachments(of: file!) ?? [])
        case "relations" where ref != nil: return try rows([name: try await (t as? any RelationManaging)?.relations(of: ref!) ?? []])
        case "intakeKeys": return try rows(try await (t as? FakeTracker)?.intakeSequences(project) ?? [:])
        case "projectSettings":
            guard let r = t as? any ProjectSettingsReading else { throw ProviderError.unsupported(.projectSettings) }
            let editable = (t as? any ProjectSettingsEditing)?.editableSettings ?? []
            return try rows(ProjectSettingsRead(settings: try await r.settings(project), editable: editable))
        case "comments" where ref != nil: return try rows(try await t.comments(ref!))
        case "timeline" where ref != nil: return try rows(try await (t as? any TimelineReading)?.timeline(ref!) ?? [])
        case "options":
            let labels = try await (t as? any LabelManaging)?.labels(project) ?? []
            return try rows(ItemOptions(labels: labels, members: [StatusOption(id: "bob", name: "Bob Stone", color: ""),
                                                                  StatusOption(id: "me", name: "Me Fake", color: "")]))
        case "intakeDetails":
            guard let t = t as? any IntakeTriaging else { throw ProviderError.unsupported(.intake) }
            var out: [String: IntakeDetail] = [:]
            for i in try args["intakeItems"]?.array?.map({ try MirrorCodec.value(IntakeItem.self, from: $0) }) ?? [] {
                out[i.workItemId] = try? await t.intakeDetail(i, in: project)
            }
            return try rows(out)
        case "intakeDetail":
            guard let t = t as? any IntakeTriaging, let i = args["intake"] else { throw ProviderError.unsupported(.intake) }
            return try rows(try await t.intakeDetail(try MirrorCodec.value(IntakeItem.self, from: i), in: project))
        default: throw ProviderError.notFound
        }
    }
}
