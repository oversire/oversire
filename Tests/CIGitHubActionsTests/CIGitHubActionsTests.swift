import XCTest
import OverSireCore
import OverSireTestKit
@testable import GitHubKit
@testable import CIGitHubActions

final class CIGitHubActionsTests: XCTestCase {
    var gh: ReplayGH!
    var ci: ActionsCI!
    var ref: RunRef { ci.runRef("acme/app", id: "77") }

    static let runJSON = #"""
        {"id":77,"name":"CI","display_title":"Fix the build","status":"completed","conclusion":"timed_out","head_branch":"main",
         "head_sha":"abc","event":"push","html_url":"https://github.com/acme/app/actions/runs/77","updated_at":"2026-10-16T10:05:00Z",
         "created_at":"2026-10-16T10:00:00Z","run_started_at":"2026-10-16T10:00:05Z","run_number":12,"run_attempt":2,"actor":{"login":"ada"}}
        """#

    override func setUp() {
        gh = ReplayGH()
        ci = ActionsCI(owner: "acme", repos: ["acme/app"], client: GitHubClient(commands: gh, http: NoHTTP(), gh: "/bin/sh"))
    }

    func testCapabilitiesAgreeWithProtocols() {
        let r = ProviderConformance.capabilities(ci!)
        XCTAssertTrue(r.passed, r.description)
    }

    func testRunMapping() async throws {
        gh.on("GET", "repos/acme/app/actions/runs?per_page=5&branch=feat%2Fx", answer("200 OK", #"{"workflow_runs":["# + Self.runJSON + "]}"))
        let runs = try await ci.runs(RunQuery(repo: ci.repoRef("acme/app"), branch: "feat/x", limit: 5))
        let r = try XCTUnwrap(runs.first)
        XCTAssertEqual(r.id, "77")
        XCTAssertEqual(r.displayTitle, "Fix the build")
        XCTAssertEqual(r.workflowName, "CI")
        XCTAssertEqual(r.actorLogin, "ada")
        XCTAssertEqual(r.attempt, 2)
        XCTAssertEqual(r.startedAt, "2026-10-16T10:00:05Z")
        XCTAssertEqual(r.phase, .completed)
        XCTAssertEqual(r.outcome, .timedOut)

        gh.on("GET", "repos/acme/app/actions/runs/77", answer("200 OK", Self.runJSON))
        let one = try await ci.run(ref)
        XCTAssertEqual(one.number, 12)
    }

    func testRunsUseTheETagCache() async throws {
        let path = "repos/acme/app/actions/runs?per_page=5"
        let q = RunQuery(repo: ci.repoRef("acme/app"), limit: 5)
        gh.on("GET", path, answer("200 OK", #"{"workflow_runs":["# + Self.runJSON + "]}", etag: "\"r1\""),
              answer("304 Not Modified", "", etag: "\"r1\""))
        _ = try await ci.runs(q)
        XCTAssertFalse(gh.calls.last?.args.contains("-H") ?? true, "no ETag before the first answer")
        let again = try await ci.runs(q)
        XCTAssertEqual(gh.calls.last?.args.suffix(2), ["-H", "If-None-Match: \"r1\""])
        XCTAssertEqual(again.map(\.id), ["77"], "a 304 gives back the kept body")
    }

    func testETagCacheDropsTheOldest() {
        let c = ETagCache(maxEntries: 2, maxBytes: 10)
        c.put("a", etag: "1", body: Data("aaaa".utf8))
        c.put("b", etag: "2", body: Data("bbbb".utf8))
        _ = c.get("a")
        c.put("c", etag: "3", body: Data("cccc".utf8))
        XCTAssertNil(c.get("b"), "b is the least recent")
        XCTAssertNotNil(c.get("a"))
        c.put("d", etag: "4", body: Data("dddddddd".utf8))
        XCTAssertNil(c.get("a"), "the byte limit drops more")
        XCTAssertNil(c.get("c"))
        XCTAssertEqual(c.get("d")?.etag, "4")
    }

    func testStatusEnums() {
        func run(_ status: String, _ conclusion: String?) -> Run {
            Run(id: "1", name: "n", displayTitle: "t", status: status, conclusion: conclusion, headBranch: "", headSha: "", event: "",
                url: "", updatedAt: "", createdAt: "", startedAt: nil, number: 1, workflowName: nil, actorLogin: nil)
        }
        XCTAssertEqual(run("in_progress", nil).phase, .running)
        XCTAssertEqual(run("waiting", nil).phase, .queued, "other GitHub states count as queued")
        XCTAssertNil(run("in_progress", nil).outcome)
        XCTAssertEqual(run("completed", "startup_failure").outcome, .startupFailure)
    }

    func testJobsAndFailures() async throws {
        gh.on("GET", "repos/acme/app/actions/runs/77/jobs?per_page=100", answer("200 OK", #"""
            {"jobs":[{"id":9,"name":"test","status":"completed","conclusion":"failure","html_url":"https://github.com/acme/app/actions/runs/77/job/9",
              "runner_name":"r1","steps":[{"name":"Checkout","status":"completed","conclusion":"success"},
                                          {"name":"Run tests","status":"completed","conclusion":"failure"}]},
                     {"id":10,"name":"lint","status":"completed","conclusion":"success","steps":[]}]}
            """#))
        gh.on("GET", "repos/acme/app/check-runs/9/annotations", answer("200 OK", #"""
            [{"message":"expected 1, got 2","path":"pkg/a_test.go","start_line":14,"annotation_level":"failure"},
             {"message":"Node 16 is old","path":".github","annotation_level":"warning"},
             {"message":"Process completed with exit code 1.","path":".github","start_line":1,"annotation_level":"failure"}]
            """#))
        let jobs = try await ci.jobs(ref)
        XCTAssertEqual(jobs.map(\.id), ["9", "10"])
        XCTAssertEqual(jobs[0].runnerName, "r1")
        XCTAssertEqual(jobs[0].steps?.count, 2)

        let f = try await ci.failures(ref)
        XCTAssertEqual(f, [Failure(job: "test", step: "Run tests",
                                   messages: ["pkg/a_test.go:14\nexpected 1, got 2", "Process completed with exit code 1."])])
    }

    func testPerform() async throws {
        XCTAssertEqual(try ActionsCI.request(.rerun, on: ref).path, "repos/acme/app/actions/runs/77/rerun")
        XCTAssertEqual(try ActionsCI.request(.rerunFailed, on: ref).path, "repos/acme/app/actions/runs/77/rerun-failed-jobs")
        XCTAssertEqual(try ActionsCI.request(.cancel, on: ref).path, "repos/acme/app/actions/runs/77/cancel")
        XCTAssertThrowsError(try ActionsCI.request(.rerun, on: RunRef(account: ci.account, repo: nil, id: "1")))

        gh.on("POST", "repos/acme/app/actions/runs/77/cancel", answer("202 Accepted", "{}"))
        try await ci.perform(.cancel, on: ref)
        XCTAssertEqual(gh.calls.last?.args.prefix(5), ["api", "-i", "-X", "POST", "repos/acme/app/actions/runs/77/cancel"])
    }

    func testRerunJob() async throws {
        gh.on("POST", "repos/acme/app/actions/jobs/9/rerun", answer("201 Created", "{}"))
        try await ci.rerun(JobRef(run: ref, id: "9"))
        XCTAssertEqual(gh.calls.last?.args.prefix(5), ["api", "-i", "-X", "POST", "repos/acme/app/actions/jobs/9/rerun"])
        do {
            try await ci.rerun(JobRef(run: RunRef(account: ci.account, repo: nil, id: "1"), id: "9"))
            XCTFail("a job without a repo must throw")
        } catch {}
    }

    func testPoll() async throws {
        let path = "repos/acme/app/actions/runs?per_page=20"
        func runs(_ status: String, _ updated: String) -> String {
            #"{"workflow_runs":[{"id":77,"name":"CI","status":""# + status + #"","run_attempt":1,"updated_at":""# + updated + #""}]}"#
        }
        gh.on("GET", path, answer("200 OK", runs("in_progress", "2026-10-16T10:00:00Z"), etag: "\"e1\""))
        let first = try await ci.poll(since: nil)
        XCTAssertTrue(first.events.isEmpty, "the first poll sets the baseline")
        XCTAssertTrue(first.busy)

        gh.on("GET", path, answer("304 Not Modified", "", etag: "\"e1\""))
        let quiet = try await ci.poll(since: first.cursor)
        XCTAssertTrue(quiet.busy, "a 304 keeps the busy state")
        XCTAssertEqual(quiet.budget?.remaining, 4900)

        gh.on("GET", path, answer("200 OK", runs("completed", "2026-10-16T10:04:00Z"), etag: "\"e2\""))
        let page = try await ci.poll(since: quiet.cursor)
        XCTAssertFalse(page.busy)
        XCTAssertEqual(page.events.map(\.action), ["completed"])
        XCTAssertEqual(page.events.first?.subject, .run(ref))
        XCTAssertEqual(page.events.first?.kind, .run)

        let again = try await ci.poll(since: page.cursor)
        XCTAssertTrue(again.events.isEmpty, "no repeats")
    }

    private func page(_ status: String, created: String) -> String {
        #"{"workflow_runs":[{"id":78,"name":"release","status":""# + status + #"","head_branch":"main","run_attempt":1,"run_number":5,"created_at":""#
            + created + #"","updated_at":""# + created + #""}]}"#
    }

    func testPollIsNotBusyForStuckRuns() async throws {
        let path = "repos/acme/app/actions/runs?per_page=20"
        gh.on("GET", path, answer("200 OK", page("queued", created: "2026-10-16T10:00:00Z"), etag: "\"e1\""))
        let stuck = try await ci.poll(since: nil)
        XCTAssertFalse(stuck.busy)
        gh.on("GET", path, answer("200 OK", page("in_progress", created: "2026-10-16T10:00:00Z"), etag: "\"e2\""))
        let live = try await ci.poll(since: nil)
        XCTAssertTrue(live.busy)
    }

    func testPollNotBusyAfter304WhenStuck() async throws {
        let path = "repos/acme/app/actions/runs?per_page=20"
        let recent = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600))
        gh.on("GET", path, answer("200 OK", page("queued", created: recent), etag: "\"e1\""))
        let first = try await ci.poll(since: nil)
        XCTAssertTrue(first.busy, "a queued run of 10 min is not stuck")
        gh.on("GET", path, answer("304 Not Modified", "", etag: "\"e1\""))
        let quiet = try await ci.poll(since: first.cursor)
        XCTAssertTrue(quiet.busy)
        var marks = try XCTUnwrap(first.cursor.decoded(as: [String: ETagMark].self))
        marks["acme/app"]?.busyUntil = Date().addingTimeInterval(-1)
        let late = try await ci.poll(since: try Cursor(encoding: marks))
        XCTAssertFalse(late.busy, "the queued run is stuck now")
        XCTAssertEqual(try late.cursor.decoded(as: [String: ETagMark].self)?["acme/app"]?.busy, false)
    }

    func testPollCommitSendsETag() async throws {
        let path = "repos/acme/app/actions/runs?head_sha=abc&per_page=20"
        let body = #"{"workflow_runs":["# + Self.runJSON + "]}"
        gh.on("GET", path, answer("200 OK", body, etag: "\"c1\""), answer("304 Not Modified", "", etag: "\"c1\""))
        let interest = CIInterest(repo: "acme/app", sha: "abc")
        let first = try await ci.pollCommit(interest, since: nil)
        XCTAssertFalse(gh.calls.last?.args.contains("-H") ?? true, "no ETag before the first answer")
        XCTAssertEqual(first.events.map(\.action), ["completed"], "the first poll gives the listed runs")
        let second = try await ci.pollCommit(interest, since: first.cursor)
        XCTAssertEqual(gh.calls.last?.args.suffix(2), ["-H", "If-None-Match: \"c1\""])
        XCTAssertTrue(second.events.isEmpty)
        XCTAssertEqual(second.cursor, first.cursor)
        XCTAssertEqual(second.budget?.remaining, 4900)
    }

    func testPollCommitIdsMatchPoll() async throws {
        let list = "repos/acme/app/actions/runs?per_page=20"
        func runs(_ status: String, _ updated: String) -> String {
            #"{"workflow_runs":[{"id":77,"name":"CI","status":""# + status + #"","run_attempt":1,"updated_at":""# + updated + #""}]}"#
        }
        gh.on("GET", list, answer("200 OK", runs("in_progress", "2026-10-16T10:00:00Z"), etag: "\"e1\""))
        let base = try await ci.poll(since: nil)
        gh.on("GET", list, answer("200 OK", runs("completed", "2026-10-16T10:04:00Z"), etag: "\"e2\""))
        let viaPoll = try await ci.poll(since: base.cursor)
        gh.on("GET", "repos/acme/app/actions/runs?branch=main&per_page=5", answer("200 OK", runs("completed", "2026-10-16T10:04:00Z")))
        let viaCommit = try await ci.pollCommit(CIInterest(repo: "acme/app", branch: "main"), since: nil)
        XCTAssertEqual(viaPoll.events.map(\.id), viaCommit.events.map(\.id), "EventMerger drops the repeat")
        XCTAssertFalse(viaCommit.busy)
    }

    func testPollCommitNeedsShaOrBranch() async {
        do {
            _ = try await ci.pollCommit(CIInterest(repo: "acme/app"), since: nil)
            XCTFail("an interest with no sha and no branch must throw")
        } catch {}
    }

    func testLogTailKeepsTheTokenOnTheAPIHost() async throws {
        let http = RecordedHTTP()
        let blob = "https://results.example.net/logs/9.txt"
        http.on("GET", "https://api.github.com/repos/acme/app/actions/jobs/9/logs", 302, headers: ["Location": blob])
        http.on("HEAD", blob, 200, headers: ["Content-Length": "40000"])
        http.on("GET", blob, 206, "art of a line\n2026-10-16T10:00:00.1Z ##[group]Run x\n2026-10-16T10:00:01.2Z FAIL pkg\n" +
                "2026-10-16T10:00:01.3Z ##[error]Process completed with exit code 1.\n")
        let c = ActionsCI(owner: "acme", client: GitHubClient(commands: gh, http: http, token: "t0k"))
        let lines = try await c.log(JobRef(run: c.runRef("acme/app", id: "77"), id: "9"), lines: 5)
        XCTAssertEqual(lines, ["FAIL pkg", "##[error]Process completed with exit code 1."])

        XCTAssertEqual(http.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer t0k")
        for r in http.requests.dropFirst() {
            XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"), "no token for \(r.url!)")
        }
        XCTAssertEqual(http.requests.last?.value(forHTTPHeaderField: "Range"), "bytes=\(40000 - ActionsCI.tailBytes)-")
    }

    func testRedirectStaysOnTheAPIHost() async throws {
        let http = RecordedHTTP()
        http.on("GET", "https://api.github.com/repos/old/app", 301, headers: ["Location": "https://api.github.com/repositories/5"])
        http.on("GET", "https://api.github.com/repositories/5", 200, #"{"id":5}"#)
        http.on("GET", "https://api.github.com/repos/evil/app", 301, headers: ["Location": "https://evil.example.com/x"])
        let client = GitHubClient(commands: gh, http: http, token: "t0k")
        let moved = try await client.json("GET", "repos/old/app") as? [String: Any]
        XCTAssertEqual(moved?["id"] as? Int, 5)
        do {
            _ = try await client.api("GET", "repos/evil/app")
            XCTFail("an other host must not get the request")
        } catch {}
        XCTAssertFalse(http.requests.contains { $0.url?.host == "evil.example.com" })
    }

    func testLogHelpers() {
        let log = "2026-10-01T23:14:09.48Z FAIL\tpkg\t300s\n2026-10-01T23:14:11.29Z ##[error]Process completed with exit code 1.\n" +
            "2026-10-01T23:14:11.32Z Post job cleanup.\n"
        XCTAssertEqual(CILog.errorSnippet(log), "FAIL\tpkg\t300s\n##[error]Process completed with exit code 1.", "the snippet ends at the error")
        XCTAssertEqual(CILog.clean("2026-10-01T23:14:09.48Z \u{1B}[32mok\u{1B}[0m pkg\n##[group]Run x\n\n[90m12:00[0m INF done\n"),
                       ["ok pkg", "12:00 INF done"])
        XCTAssertTrue(CILog.isError("##[error]boom") && CILog.isError("--- FAIL: TestX") && CILog.isError("panic: nil map"))
        XCTAssertFalse(CILog.isError("ok  pkg 0.3s") || CILog.isError("errors are fine"))
        let long = (1...40).map { "line \($0)" }.joined(separator: "\n")
        XCTAssertEqual(CILog.errorSnippet(long).split(separator: "\n").count, CILog.snippetLines, "no marker gives the last lines")
    }

    func testDescriptor() throws {
        struct Secrets: SecretReader { func secret(_ key: String) -> String? { nil } }
        let env = ProviderEnvironment(http: NoHTTP(), commands: gh, secrets: Secrets())
        let made = try ActionsCI.descriptor.make(AccountConfig(account: AccountID(provider: .githubActions, id: "acme"),
                                                               values: ["repos": "acme/app, acme/web"]), env)
        XCTAssertEqual((made as? ActionsCI)?.repoPaths, ["acme/app", "acme/web"])
        XCTAssertEqual(ActionsCI.descriptor.layer, .ci)
        let spaced = try ActionsCI.descriptor.make(AccountConfig(account: AccountID(provider: .githubActions, id: "acme"),
                                                                 values: ["repos": " a/b , ,c/d "]), env)
        XCTAssertEqual((spaced as? ActionsCI)?.repoPaths, ["a/b", "c/d"])
    }

    // MARK: Dispatch and gates

    func testDispatchSendsBodyOnStdin() async throws {
        gh.on("POST", "repos/o/r/actions/workflows/ci.yml/dispatches",
              answer("200 OK", #"{"workflow_run_id": 42, "html_url": "https://github.com/o/r/actions/runs/42"}"#))
        let repo = ci.repoRef("o/r")
        let started = try await ci.dispatch(repo, pipeline: "ci.yml", ref: "main", inputs: ["env": "prod"])
        XCTAssertEqual(started?.id, "42")
        XCTAssertEqual(started?.repo, repo)
        let call = try XCTUnwrap(gh.calls.last)
        XCTAssertEqual(call.args.prefix(5), ["api", "-i", "-X", "POST", "repos/o/r/actions/workflows/ci.yml/dispatches"])
        XCTAssertTrue(call.args.suffix(2) == ["--input", "-"])
        let body = try XCTUnwrap(gh.body())
        XCTAssertEqual(body["ref"] as? String, "main")
        XCTAssertEqual(body["inputs"] as? [String: String], ["env": "prod"])
        XCTAssertEqual(body["return_run_details"] as? Bool, true)
    }

    func testDispatchNoContentGivesNil() async throws {
        gh.on("POST", "repos/o/r/actions/workflows/ci.yml/dispatches", answer("204 No Content", ""))
        let started = try await ci.dispatch(ci.repoRef("o/r"), pipeline: "ci.yml", ref: "main", inputs: [:])
        XCTAssertNil(started)
    }

    func testDispatchUnknownWorkflow() async {
        gh.on("POST", "repos/o/r/actions/workflows/nope.yml/dispatches", answer("404 Not Found", #"{"message":"Not Found"}"#))
        do {
            _ = try await ci.dispatch(ci.repoRef("o/r"), pipeline: "nope.yml", ref: "main", inputs: [:])
            XCTFail("expected notFound")
        } catch {
            XCTAssertEqual(error as? ProviderError, .notFound)
        }
    }

    func testGatesMapsPendingDeployments() async throws {
        gh.on("GET", "repos/acme/app/actions/runs/77/pending_deployments", answer("200 OK", #"""
            [{"environment":{"id":161,"name":"production","html_url":"https://github.com/acme/app/deployments/activity_log?environments_filter=production"},
              "current_user_can_approve":true},
             {"environment":{"id":162,"name":"staging"},"current_user_can_approve":false}]
            """#))
        let gates = try await ci.gates(ref)
        XCTAssertEqual(gates.map(\.id), ["161", "162"])
        XCTAssertEqual(gates.map(\.name), ["production", "staging"])
        XCTAssertEqual(gates.map(\.canApprove), [true, false])
        XCTAssertNotNil(gates[0].url)
        XCTAssertNil(gates[1].url)
    }

    func testApprovePostsEnvironmentIds() async throws {
        gh.on("POST", "repos/acme/app/actions/runs/77/pending_deployments", answer("200 OK", "[]"))
        try await ci.approve(ref, gates: ["1"], comment: "c")
        let body = try XCTUnwrap(gh.body())
        XCTAssertEqual(body["environment_ids"] as? [Int], [1])
        XCTAssertEqual(body["state"] as? String, "approved")
        XCTAssertEqual(body["comment"] as? String, "c")
    }

    func testApproveForbidden() async {
        gh.on("POST", "repos/acme/app/actions/runs/77/pending_deployments", answer("403 Forbidden", #"{"message":"Forbidden"}"#))
        do {
            try await ci.approve(ref, gates: ["1"], comment: "c")
            XCTFail("expected forbidden")
        } catch {
            XCTAssertEqual(error as? ProviderError, .forbidden)
        }
    }

    // MARK: History (OVERSIRE-638)

    static let releaseRun = #"""
        {"id":47168900263,"name":"Release","display_title":"Merge pull request #4","status":"completed","conclusion":"success","head_branch":"main",
         "head_sha":"068f50863db61c117df1ae4c6eb754cde9035bf7","event":"push","html_url":"https://github.com/acme/app/actions/runs/47168900263",
         "updated_at":"2026-12-03T18:10:47Z","created_at":"2026-12-03T18:00:42Z","run_started_at":"2026-12-03T18:00:42Z","run_number":117,"run_attempt":1,
         "path":".github/workflows/release.yml@refs/heads/main","workflow_id":387232206,
         "head_commit":{"id":"068f50863db61c117df1ae4c6eb754cde9035bf7","tree_id":"562f9a0af8141c61de558fb94d65befd49f55025"},"actor":{"login":"flarco"}}
        """#

    func testRunParsesTreeIdPathAndWorkflowId() async throws {
        gh.on("GET", "repos/acme/app/actions/runs/47168900263", answer("200 OK", Self.releaseRun))
        let r = try await ci.run(ci.runRef("acme/app", id: "47168900263"))
        XCTAssertEqual(r.headTreeId, "562f9a0af8141c61de558fb94d65befd49f55025")
        XCTAssertEqual(r.workflowPath, ".github/workflows/release.yml", "the ref after @ is cut")
        XCTAssertEqual(r.workflowId, "387232206")
        gh.on("GET", "repos/acme/app/actions/runs/77", answer("200 OK", Self.runJSON))
        let old = try await ci.run(ref)
        XCTAssertNil(old.headTreeId)
        XCTAssertNil(old.workflowPath)
    }

    func testJobParsesAttemptCreatedAtLabels() throws {
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(#"""
            {"id":144476517823,"name":"build (x86_64)","status":"completed","conclusion":"success","run_attempt":2,
             "created_at":"2026-12-03T18:00:43Z","started_at":"2026-12-03T18:00:45Z","labels":["macos-15"],"steps":[]}
            """#.utf8)) as? [String: Any])
        let j = try XCTUnwrap(ActionsCI.job(o))
        XCTAssertEqual(j.attempt, 2)
        XCTAssertEqual(j.createdAt, "2026-12-03T18:00:43Z")
        XCTAssertEqual(j.labels, ["macos-15"])
    }

    func testRunsWithSinceAddsCreatedFilterAndPage() async throws {
        let since = ISO8601DateFormatter().date(from: "2026-11-03T15:30:00Z")!
        let r = ci.repoRef("acme/app")
        gh.on("GET", "repos/acme/app/actions/runs?per_page=100&created=%3E%3D2026-11-03&page=2", answer("200 OK", #"{"workflow_runs":["# + Self.runJSON + "]}"))
        let runs = try await ci.runs(RunQuery(repo: r, limit: 100, since: since, page: 2))
        XCTAssertEqual(runs.map(\.id), ["77"])
        let until = ISO8601DateFormatter().date(from: "2026-11-05T01:00:00Z")!
        gh.on("GET", "repos/acme/app/actions/runs?per_page=100&created=2026-11-03..2026-11-05&page=1", answer("200 OK", #"{"workflow_runs":[]}"#))
        _ = try await ci.runs(RunQuery(repo: r, limit: 100, since: since, until: until))
        // No `since`: the URL is the same as before.
        gh.on("GET", "repos/acme/app/actions/runs?per_page=5", answer("200 OK", #"{"workflow_runs":[]}"#))
        _ = try await ci.runs(RunQuery(repo: r, limit: 5))
        XCTAssertEqual(gh.calls.last?.args.contains("repos/acme/app/actions/runs?per_page=5"), true)
    }

    func testAllJobsUsesFilterAllAndPages() async throws {
        func job(_ id: Int, _ attempt: Int) -> String {
            #"{"id":\#(id),"name":"test","status":"completed","conclusion":"success","run_attempt":\#(attempt),"labels":["ubuntu-latest"]}"#
        }
        let page1 = (1...100).map { job($0, 1) }.joined(separator: ",")
        gh.on("GET", "repos/acme/app/actions/runs/77/jobs?filter=all&per_page=100&page=1", answer("200 OK", #"{"jobs":["# + page1 + "]}"))
        gh.on("GET", "repos/acme/app/actions/runs/77/jobs?filter=all&per_page=100&page=2", answer("200 OK", #"{"jobs":["# + job(101, 2) + "]}"))
        let jobs = try await ci.allJobs(ref)
        XCTAssertEqual(jobs.count, 101)
        XCTAssertEqual(jobs.last?.attempt, 2)
        XCTAssertEqual(Set(jobs.compactMap(\.attempt)), [1, 2])
    }

    func testJobEncodingKeepsOldBytes() throws {
        let j = Job(id: "1", name: "n", status: nil, conclusion: nil, url: nil, startedAt: nil, completedAt: nil, runnerName: nil, steps: nil)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        XCTAssertEqual(String(decoding: try enc.encode(j), as: UTF8.self), #"{"id":"1","name":"n"}"#)
    }
}
