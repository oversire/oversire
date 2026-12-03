import Foundation
import GitHubKit
import OverSireCore

extension ActionsCI {
    /// The run list of each repo with its ETag. A 304 answer does not count against the quota.
    /// A new repo sets its baseline and gives no events. A run in progress makes the page busy. A stuck run does not.
    public func poll(since: Cursor?) async throws -> EventPage {
        var marks = since?.decoded(as: [String: ETagMark].self) ?? [:]
        var events: [ProviderEvent] = []
        var budget: RateBudget?
        for path in repoPaths {
            let a = try await client.api("GET", "repos/\(path)/actions/runs?per_page=20", etag: marks[path]?.etag)
            budget = a.budget ?? budget
            if a.status == 304 {
                if let m = marks[path], m.busy == true, !m.isBusy() { marks[path]?.busy = false }
                continue
            }
            let o = (try? JSONSerialization.jsonObject(with: a.body)) as? [String: Any]
            let runs = (o?["workflow_runs"] as? [[String: Any]] ?? []).compactMap(Self.run)
            let newest = runs.compactMap { parseISO($0.updatedAt) }.max()
            let (busy, until) = Self.busyState(runs)
            guard let mark = marks[path] else {
                marks[path] = ETagMark(etag: a.etag, at: newest ?? Date(timeIntervalSince1970: 0), busy: busy, busyUntil: until)
                continue
            }
            events += runEvents(runs, path: path, after: mark.at)
            marks[path] = ETagMark(etag: a.etag, at: max(mark.at, newest ?? mark.at), busy: busy, busyUntil: until)
        }
        return EventPage(events: events.sorted { $0.at < $1.at }, cursor: try Cursor(encoding: marks),
                         budget: budget, busy: marks.values.contains { $0.busy == true })
    }

    /// An unfinished run that is not stuck makes a repo busy. `until` is the time when the oldest queued run becomes stuck.
    /// It is nil when a run is in progress, or a run waits for approval, because those runs stay busy.
    static func busyState(_ runs: [Run], now: Date = Date()) -> (busy: Bool, until: Date?) {
        let stuck = runs.stuck(now: now)
        let live = runs.filter { $0.phase != .completed && !stuck.covers($0) }
        guard !live.isEmpty else { return (false, nil) }
        var until: Date?
        for r in live {
            guard r.waitsToStart, r.status != "waiting", let s = r.startDate else { return (true, nil) }
            let t = s.addingTimeInterval(Run.stuckAfter)
            until = until.map { min($0, t) } ?? t
        }
        return (true, until)
    }

    func runEvents(_ runs: [Run], path: String, after: Date) -> [ProviderEvent] {
        runs.compactMap { r in
            guard let at = parseISO(r.updatedAt), at > after else { return nil }
            let ref = runRef(path, id: r.id, attempt: r.attempt)
            return ProviderEvent(id: "github-actions-\(path)#\(r.id)-\(ref.attempt)-\(r.status)-\(Int(at.timeIntervalSince1970))", provider: .githubActions,
                                 account: account, kind: .run, action: r.phase == .running ? "started" : r.status,
                                 subject: .run(ref), at: at,
                                 summary: EventSummary(title: r.workflowName ?? r.name, status: r.status,
                                                       conclusion: r.conclusion, actor: r.actorLogin))
        }
    }
}

extension ActionsCI {
    /// The runs of one commit (or the newest runs of a branch), with the ETag in the cursor.
    /// A 304 answer gives no events, the same cursor and the budget. The first poll gives the events of all listed runs.
    public func pollCommit(_ i: CIInterest, since: Cursor?) async throws -> EventPage {
        let mark = since?.decoded(as: ETagMark.self)
        let query: String
        if let sha = i.sha { query = "head_sha=\(sha)&per_page=20" }
        else if let b = i.branch?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { query = "branch=\(b)&per_page=5" }
        else { throw ProviderError.notFound }
        let a = try await client.api("GET", "repos/\(i.repo)/actions/runs?\(query)", etag: mark?.etag)
        let cursor = try since ?? Cursor(encoding: ETagMark(etag: nil, at: Date(timeIntervalSince1970: 0)))
        if a.status == 304 { return EventPage(events: [], cursor: cursor, budget: a.budget, busy: mark?.isBusy() ?? false) }
        let o = (try? JSONSerialization.jsonObject(with: a.body)) as? [String: Any]
        let runs = (o?["workflow_runs"] as? [[String: Any]] ?? []).compactMap(Self.run)
        let newest = runs.compactMap { parseISO($0.updatedAt) }.max()
        let (busy, until) = Self.busyState(runs)
        let after = mark?.at ?? Date(timeIntervalSince1970: 0)
        let next = ETagMark(etag: a.etag, at: max(after, newest ?? after), busy: busy, busyUntil: until)
        return EventPage(events: runEvents(runs, path: i.repo, after: after).sorted { $0.at < $1.at },
                         cursor: try Cursor(encoding: next), budget: a.budget, busy: busy)
    }
}
