import Foundation
import OverSireCore

/// The events table of the daemon. A member daemon sends its rows to the home daemon. New rows come as event frames.
extension MachineRuntime: EventSink {
    public func append(_ drafts: [EventDraft]) async throws {
        guard !drafts.isEmpty else { return }
        try await client.appendEvents(drafts)
    }

    public func setItemLinks(_ links: [ItemLink]) async throws { try await client.setItemLinks(links) }

    public func events(_ q: Event.Query) async throws -> Event.Page { try await client.events(q) }

    /// The rows of the events table after `after`, oldest first. `project` has no case, and `since` is the oldest `at`.
    public func eventRows(kinds: [String], project: String? = nil, since: Date? = nil, after: Int64 = 0,
                          limit: Int? = nil) async throws -> Event.Page {
        try await client.eventRows(kinds: kinds, project: project, since: since, after: after, limit: limit)
    }
}
