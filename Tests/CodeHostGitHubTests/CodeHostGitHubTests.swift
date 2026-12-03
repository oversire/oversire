import XCTest
import OverSireCore
import OverSireTestKit
@testable import GitHubKit
@testable import CodeHostGitHub

final class CodeHostGitHubTests: XCTestCase {
    var gh: ReplayGH!
    var host: GitHubCodeHost!
    var repo: RepoRef { host.repoRef("acme/app") }

    override func setUp() {
        gh = ReplayGH()
        host = GitHubCodeHost(owner: "acme", repos: ["acme/app"],
                              client: GitHubClient(commands: gh, http: NoHTTP(), gh: "/bin/sh"))
    }

    func testCapabilitiesAgreeWithProtocols() {
        let r = ProviderConformance.capabilities(host!)
        XCTAssertTrue(r.passed, r.description)
    }

    func testParseCLIOutput() throws {
        let a = try XCTUnwrap(GitHubClient.parse(Data(answer("304 Not Modified", "", etag: "\"e1\"").utf8)))
        XCTAssertEqual(a.status, 304)
        XCTAssertEqual(a.etag, "\"e1\"")
        XCTAssertEqual(a.budget?.remaining, 4900)
        XCTAssertNil(GitHubClient.parse(Data("To get started with GitHub CLI, please run: gh auth login".utf8)))
    }

    func testCLIErrorsBeforeAnAnswer() {
        XCTAssertEqual(GitHubClient.error(stderr: "API rate limit exceeded. Authenticated requests get a higher rate limit"),
                       .rateLimited(retryAfter: nil), "rate limit wins over auth")
        XCTAssertEqual(GitHubClient.error(stderr: "To get started with GitHub CLI, please run:  gh auth login"), .unauthorized)
        XCTAssertEqual(GitHubClient.error(stderr: "GraphQL: Could not resolve to a Repository"), .notFound)
        XCTAssertEqual(GitHubClient.hint(.unauthorized), "Not authenticated. Run: gh auth login")
    }

    func testStatusMapping() async {
        gh.on("GET", "repos/acme/app/commits/abc", answer("403 Forbidden", #"{"message":"API rate limit exceeded"}"#, remaining: 0))
        do { _ = try await host.commitMessage(repo, sha: "abc"); XCTFail("no error") }
        catch { guard case ProviderError.rateLimited(let wait)? = error as? ProviderError else { return XCTFail("\(error)") }
                XCTAssertNotNil(wait) }
        gh.on("GET", "repos/acme/app/commits/abc", answer("422 Unprocessable Entity", #"{"message":"No commit found"}"#))
        do { _ = try await host.commitMessage(repo, sha: "abc"); XCTFail("no error") }
        catch { XCTAssertEqual(error as? ProviderError, .vendor(code: "422", message: "No commit found")) }
    }

    func testProbeAndCommitMessage() async throws {
        gh.on("GET", "user", answer("200 OK", #"{"login":"ada","id":42,"name":""}"#))
        let me = try await host.probe()
        XCTAssertEqual(me.person, PersonRef(id: "42", name: "ada", login: "ada"))
        gh.on("GET", "repos/acme/app/commits/abc", answer("200 OK", #"{"commit":{"message":"Fix it.\n\nBody\n"}}"#))
        let message = try await host.commitMessage(repo, sha: "abc")
        XCTAssertEqual(message, "Fix it.\n\nBody")
    }

    func testChangesPutReviewRequestsFirst() async throws {
        func pr(_ n: Int, _ title: String) -> String {
            #"{"number":\#(n),"title":"\#(title)","state":"OPEN","author":{"login":"bo"},"headRefName":"f","baseRefName":"main","url":"https://github.com/acme/app/pull/\#(n)","createdAt":"2026-10-16T10:00:00Z","updatedAt":"2026-10-16T11:00:00Z","reviewDecision":null,"additions":3,"deletions":1,"isDraft":false,"labels":{"nodes":[{"name":"bug","color":"d73a4a"}]},"body":"b"}"#
        }
        gh.on("POST", "graphql",
              answer("200 OK", #"{"data":{"search":{"nodes":[\#(pr(1, "Review me"))]}}}"#),
              answer("200 OK", #"{"data":{"search":{"nodes":[\#(pr(1, "Review me")),\#(pr(2, "Mine")),{}]}}}"#))
        let list = try await host.changes(repo, ChangeFilter(limit: 20))
        XCTAssertEqual(list.map(\.number), [1, 2])
        XCTAssertEqual(list.map(\.mine), [false, true])
        XCTAssertEqual(list[0].labels, [.init(name: "bug", color: "d73a4a")])
        let vars = gh.body(1)?["variables"] as? [String: Any]
        XCTAssertEqual(vars?["q"] as? String, "repo:acme/app is:pr is:open review-requested:@me")
        XCTAssertEqual(vars?["n"] as? Int, 20)
        XCTAssertEqual(gh.calls[1].args, ["api", "-i", "-X", "POST", "graphql", "--input", "-"], "the body goes through stdin")
    }

    func testEachChangeActionMakesOneRequest() {
        let c = ChangeRef(repo: repo, number: 7, url: URL(string: "https://github.com/acme/app/pull/7")!)
        func check(_ a: ChangeAction, _ method: String, _ path: String, _ body: NSDictionary, line: UInt = #line) {
            let r = GitHubCodeHost.request(a, on: c)
            XCTAssertEqual(r.method, method, line: line)
            XCTAssertEqual(r.path, path, line: line)
            XCTAssertEqual(r.body as NSDictionary, body, line: line)
        }
        check(.approve(nil), "POST", "repos/acme/app/pulls/7/reviews", ["event": "APPROVE"])
        check(.approve("LGTM"), "POST", "repos/acme/app/pulls/7/reviews", ["event": "APPROVE", "body": "LGTM"])
        check(.requestChanges("Fix x"), "POST", "repos/acme/app/pulls/7/reviews", ["event": "REQUEST_CHANGES", "body": "Fix x"])
        check(.comment("Hi"), "POST", "repos/acme/app/issues/7/comments", ["body": "Hi"])
        check(.merge(.squash), "PUT", "repos/acme/app/pulls/7/merge", ["merge_method": "squash"])
        check(.close, "PATCH", "repos/acme/app/pulls/7", ["state": "closed"])
    }

    func testBranchCleanup() async throws {
        gh.on("GET", "repos/acme/app/pulls?state=all&per_page=20&head=acme%3Aoversire-1%2Fx", answer("200 OK", #"""
            [{"number":9,"title":"B","state":"closed","merged_at":"2026-10-20T10:00:00Z","user":{"login":"ada"},"head":{"ref":"oversire-1/x"},"base":{"ref":"main"},"html_url":"u"},
             {"number":8,"title":"A","state":"closed","merged_at":null,"head":{"ref":"oversire-1/x"},"base":{"ref":"main"}},
             {"number":7,"title":"C","state":"open","head":{"ref":"oversire-1/x"},"base":{"ref":"main"}}]
            """#))
        let list = try await host.changes(repo, head: "oversire-1/x")
        XCTAssertEqual(list.map(\.state), ["MERGED", "CLOSED", "OPEN"])
        XCTAssertEqual(list.first?.headRefName, "oversire-1/x")
        gh.on("DELETE", "repos/acme/app/git/refs/heads/oversire-1/x", answer("204 No Content", ""))
        try await host.deleteBranch(repo, name: "oversire-1/x")
        gh.on("DELETE", "repos/acme/app/git/refs/heads/gone", answer("422 Unprocessable Entity", #"{"message":"Reference does not exist"}"#))
        try await host.deleteBranch(repo, name: "gone")
        gh.on("DELETE", "repos/acme/app/git/refs/heads/locked", answer("403 Forbidden", #"{"message":"no"}"#))
        do { try await host.deleteBranch(repo, name: "locked"); XCTFail("no error") } catch {}
    }

    private let prJSON = #"{"number":7,"node_id":"PR_node7","title":"Add it","state":"open","draft":false,"user":{"login":"ada"},"head":{"ref":"big-3/x","sha":"abc123456789"},"base":{"ref":"main"},"html_url":"https://github.com/acme/app/pull/7"}"#

    func testOpenPostsReadyPR() async throws {
        gh.on("POST", "repos/acme/app/pulls", answer("201 Created", prJSON))
        let c = try await host.open(repo, ChangeDraft(head: "big-3/x", base: "dev", title: "Add it", body: "Body\n\nItem: BIG-3"))
        XCTAssertEqual(gh.calls.last?.args, ["api", "-i", "-X", "POST", "repos/acme/app/pulls", "--input", "-"])
        let b = try XCTUnwrap(gh.body())
        XCTAssertEqual(b["draft"] as? Bool, false)
        XCTAssertEqual(b["head"] as? String, "big-3/x")
        XCTAssertEqual(b["base"] as? String, "dev")
        XCTAssertEqual(b["title"] as? String, "Add it")
        XCTAssertEqual(b["body"] as? String, "Body\n\nItem: BIG-3")
        XCTAssertEqual(c.number, 7)
        XCTAssertEqual(c.headSha, "abc123456789")
        XCTAssertEqual(c.state, "OPEN")
    }

    func testOpenWithNoBaseUsesTheDefaultBranch() async throws {
        gh.on("GET", "repos/acme/app", answer("200 OK", #"{"default_branch":"trunk"}"#))
        gh.on("POST", "repos/acme/app/pulls", answer("201 Created", prJSON))
        _ = try await host.open(repo, ChangeDraft(head: "big-3/x", title: "t", body: "b"))
        XCTAssertEqual(gh.body()?["base"] as? String, "trunk")
    }

    func testOpenUpdatesAPRThatExists() async throws {
        gh.on("POST", "repos/acme/app/pulls", answer("422 Unprocessable Entity", #"{"message":"Validation Failed: A pull request already exists for acme:big-3/x."}"#))
        gh.on("GET", "repos/acme/app/pulls?state=all&per_page=20&head=acme%3Abig-3%2Fx", answer("200 OK", "[\(prJSON)]"))
        gh.on("PATCH", "repos/acme/app/pulls/7", answer("200 OK", prJSON))
        let c = try await host.open(repo, ChangeDraft(head: "big-3/x", base: "main", title: "New title", body: "b"))
        XCTAssertEqual(c.number, 7)
        XCTAssertEqual(gh.body()?["title"] as? String, "New title")
    }

    func testUpdateMarksDraftReady() async throws {
        let draft = prJSON.replacingOccurrences(of: #""draft":false"#, with: #""draft":true"#)
        gh.on("PATCH", "repos/acme/app/pulls/7", answer("200 OK", draft))
        gh.on("POST", "graphql", answer("200 OK", #"{"data":{"markPullRequestReadyForReview":{"pullRequest":{"number":7}}}}"#))
        let c = try await host.update(repo, number: 7, ChangeDraft(head: "big-3/x", base: "dev", title: "T", body: "B"))
        XCTAssertFalse(c.isDraft)
        XCTAssertEqual(gh.calls.count, 2)
        let patch = try XCTUnwrap(gh.body(0))
        XCTAssertEqual(patch["title"] as? String, "T")
        XCTAssertEqual(patch["base"] as? String, "dev")
        let vars = gh.body(1)?["variables"] as? [String: Any]
        XCTAssertEqual(vars?["id"] as? String, "PR_node7")
        XCTAssertTrue((gh.body(1)?["query"] as? String)?.contains("markPullRequestReadyForReview") == true)
    }

    func testUpdateOfAReadyPRMakesNoGraphQLCall() async throws {
        gh.on("PATCH", "repos/acme/app/pulls/7", answer("200 OK", prJSON))
        _ = try await host.update(repo, number: 7, ChangeDraft(head: "big-3/x", title: "T", body: "B"))
        XCTAssertEqual(gh.calls.count, 1)
        XCTAssertNil(gh.body(0)?["base"], "no base: the PR keeps its base")
    }

    func testDefaultBranch() async throws {
        gh.on("GET", "repos/acme/app", answer("200 OK", #"{"default_branch":"main","private":true}"#))
        let b = try await host.defaultBranch(repo)
        XCTAssertEqual(b, "main")
        XCTAssertEqual(gh.calls.last?.args.prefix(5).last, "repos/acme/app")
    }

    func testPerformSendsTheBody() async throws {
        gh.on("PUT", "repos/acme/app/pulls/7/merge", answer("200 OK", #"{"merged":true}"#))
        try await host.perform(.merge(.rebase), on: ChangeRef(repo: repo, number: 7, url: URL(string: "https://github.com/acme/app/pull/7")!))
        XCTAssertEqual(gh.body()?["merge_method"] as? String, "rebase")
    }

    func testReposFollowPages() async throws {
        gh.on("POST", "graphql",
              answer("200 OK", #"{"data":{"repositoryOwner":{"repositories":{"nodes":[{"nameWithOwner":"acme/zed","isPrivate":true}],"pageInfo":{"hasNextPage":true,"endCursor":"c1"}}}}}"#),
              answer("200 OK", #"{"data":{"repositoryOwner":{"repositories":{"nodes":[{"nameWithOwner":"acme/app","isPrivate":false}],"pageInfo":{"hasNextPage":false}}}}}"#))
        let repos = try await host.repos()
        XCTAssertEqual(repos.map(\.ref.path), ["acme/app", "acme/zed"])
        XCTAssertEqual((gh.body(1)?["variables"] as? [String: Any])?["after"] as? String, "c1")
    }

    func testPollUsesETags() async throws {
        let path = "repos/acme/app/pulls?state=all&sort=updated&direction=desc&per_page=30"
        gh.on("GET", path, answer("200 OK", #"[{"number":1,"title":"Old","state":"open","html_url":"https://github.com/acme/app/pull/1","created_at":"2026-10-16T08:00:00Z","updated_at":"2026-10-16T10:00:00Z"}]"#, etag: "\"e1\""))
        let first = try await host.poll(since: nil)
        XCTAssertTrue(first.events.isEmpty, "the first poll sets the baseline")

        gh.on("GET", path, answer("304 Not Modified", "", etag: "\"e1\""))
        let quiet = try await host.poll(since: first.cursor)
        XCTAssertTrue(quiet.events.isEmpty)
        XCTAssertEqual(gh.calls.last?.args.suffix(2), ["-H", "If-None-Match: \"e1\""])

        gh.on("GET", path, answer("200 OK", #"[{"number":2,"title":"New","state":"open","user":{"login":"bo"},"html_url":"https://github.com/acme/app/pull/2","created_at":"2026-10-16T11:00:00Z","updated_at":"2026-10-16T11:00:00Z"},{"number":1,"title":"Old","state":"closed","merged_at":"2026-10-16T10:30:00Z","html_url":"https://github.com/acme/app/pull/1","created_at":"2026-10-16T08:00:00Z","updated_at":"2026-10-16T10:30:00Z"}]"#, etag: "\"e2\"", remaining: 100))
        let page = try await host.poll(since: quiet.cursor)
        XCTAssertEqual(page.events.map(\.action), ["merged", "opened"])
        XCTAssertEqual(page.events.last?.subject,
                       .change(ChangeRef(repo: repo, number: 2, url: URL(string: "https://github.com/acme/app/pull/2")!)))
        XCTAssertEqual(page.events.last?.summary?.actor, "bo")
        XCTAssertEqual(page.budget?.remaining, 100, "the scheduler gets the budget from the page")

        let again = try await host.poll(since: page.cursor)
        XCTAssertTrue(again.events.isEmpty, "no repeats")
    }

    func testChangesSkipGraphQLWhenTheOpenListIsTheSame() async throws {
        let gate = "repos/acme/app/pulls?state=open&per_page=100"
        gh.on("GET", gate, answer("200 OK", "[]", etag: "\"g1\""), answer("304 Not Modified", "", etag: "\"g1\""),
              answer("200 OK", "[]", etag: "\"g2\""))
        gh.on("POST", "graphql", answer("200 OK", #"{"data":{"search":{"nodes":[{"number":4,"title":"Fix"}]}}}"#))
        let f = ChangeFilter(mine: false)
        let graphQL = { self.gh.calls.filter { $0.args[4] == "graphql" }.count }
        _ = try await host.changes(repo, f)
        XCTAssertEqual(graphQL(), 1)
        let kept = try await host.changes(repo, f)
        XCTAssertEqual(kept.map(\.number), [4])
        XCTAssertEqual(graphQL(), 1, "a 304 keeps the last result")
        XCTAssertEqual(gh.calls.last?.args.suffix(2), ["-H", "If-None-Match: \"g1\""])
        _ = try await host.changes(repo, ChangeFilter(mine: true))
        XCTAssertEqual(graphQL(), 3, "a new list or filter searches again")
    }

    // MARK: Search lag

    private let lagGate = "repos/acme/app/pulls?state=open&per_page=100"
    private let lagNow = parseISO("2026-12-03T18:40:00Z")!

    private func lagHost() -> GitHubCodeHost {
        let t = lagNow
        return GitHubCodeHost(owner: "acme", repos: ["acme/app"], client: GitHubClient(commands: gh, http: NoHTTP(), gh: "/bin/sh"), now: { t })
    }

    /// A REST pull created `age` seconds before `lagNow`.
    private func restPR(_ n: Int, by login: String, age: TimeInterval, draft: Bool = false, reviewers: [String] = []) -> String {
        let created = ISO8601DateFormatter().string(from: lagNow.addingTimeInterval(-age))
        let who = reviewers.map { #"{"login":"\#($0)"}"# }.joined(separator: ",")
        return #"{"number":\#(n),"title":"PR \#(n)","state":"open","draft":\#(draft),"user":{"login":"\#(login)"},"requested_reviewers":[\#(who)],"head":{"ref":"f\#(n)","sha":"s\#(n)"},"base":{"ref":"main"},"html_url":"https://github.com/acme/app/pull/\#(n)","created_at":"\#(created)","updated_at":"\#(created)"}"#
    }

    private func searchAnswer(_ nodes: [Int] = []) -> String {
        let list = nodes.map { #"{"number":\#($0),"title":"PR \#($0)","author":{"login":"ada"}}"# }.joined(separator: ",")
        return answer("200 OK", #"{"data":{"viewer":{"login":"ada"},"search":{"nodes":[\#(list)]}}}"#)
    }

    private func graphQLCount() -> Int { gh.calls.filter { $0.args[4] == "graphql" }.count }

    func testChangesShowANewOwnPRBeforeTheSearchHasIt() async throws {
        let list = "[\(restPR(30, by: "ada", age: 60))]"
        gh.on("GET", lagGate, answer("200 OK", list, etag: "\"g1\""), answer("200 OK", list, etag: "\"g1\""),
              answer("200 OK", list, etag: "\"g1\""), answer("304 Not Modified", "", etag: "\"g1\""))
        gh.on("POST", "graphql", searchAnswer(), searchAnswer(), searchAnswer([30]))
        let h = lagHost()
        let f = ChangeFilter(reviewRequested: false)

        let first = try await h.changes(repo, f)
        XCTAssertEqual(first.map(\.number), [30])
        XCTAssertEqual(first.map(\.mine), [true])
        XCTAssertEqual(graphQLCount(), 1)

        _ = try await h.changes(repo, f)
        XCTAssertEqual(graphQLCount(), 2, "nothing was kept: the search runs again")
        XCTAssertFalse(try XCTUnwrap(gh.calls.last(where: { $0.args[4] == lagGate })).args.contains("-H"), "no ETag was sent")

        let third = try await h.changes(repo, f)
        XCTAssertEqual(third.map(\.number), [30])
        XCTAssertEqual(graphQLCount(), 3)

        let kept = try await h.changes(repo, f)
        XCTAssertEqual(kept.map(\.number), [30])
        XCTAssertEqual(graphQLCount(), 3, "the search has the PR: the 304 keeps the list")
        XCTAssertEqual(gh.calls.last?.args.suffix(2), ["-H", "If-None-Match: \"g1\""])
    }

    func testChangesKeepTheListWhenANewPRIsNotMine() async throws {
        let list = "[\(restPR(31, by: "bo", age: 60))]"
        gh.on("GET", lagGate, answer("200 OK", list, etag: "\"g1\""), answer("304 Not Modified", "", etag: "\"g1\""))
        gh.on("POST", "graphql", searchAnswer())
        let h = lagHost()
        let f = ChangeFilter(reviewRequested: false)
        let first = try await h.changes(repo, f)
        XCTAssertTrue(first.isEmpty)
        _ = try await h.changes(repo, f)
        XCTAssertEqual(graphQLCount(), 1)
    }

    func testChangesKeepTheListWhenTheMissingPRIsOld() async throws {
        let list = "[\(restPR(30, by: "ada", age: 700))]"
        gh.on("GET", lagGate, answer("200 OK", list, etag: "\"g1\""), answer("304 Not Modified", "", etag: "\"g1\""))
        gh.on("POST", "graphql", searchAnswer())
        let h = lagHost()
        let f = ChangeFilter(reviewRequested: false)
        let first = try await h.changes(repo, f)
        XCTAssertEqual(first.map(\.number), [30])
        let kept = try await h.changes(repo, f)
        XCTAssertEqual(kept.map(\.number), [30])
        XCTAssertEqual(graphQLCount(), 1)
    }

    func testUnseenFollowsTheFilter() throws {
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data("""
            [\(restPR(1, by: "ada", age: 60)), \(restPR(2, by: "ada", age: 60, draft: true)),
             \(restPR(3, by: "bo", age: 60, reviewers: ["ada"])), \(restPR(4, by: "bo", age: 60)),
             \(restPR(5, by: "ada", age: 60))]
            """.utf8)) as? [[String: Any]])
        let have = [ChangeRequest(number: 5, title: "x", state: "OPEN", author: .init(login: "ada"), headRefName: "", baseRefName: "",
                                  url: "", createdAt: "", updatedAt: "", reviewDecision: nil, additions: 0, deletions: 0,
                                  isDraft: false, labels: [], body: nil)]
        func numbers(_ f: ChangeFilter) -> [Int] { GitHubCodeHost.unseen(rows, in: have, login: "ada", f).map(\.number) }
        XCTAssertEqual(numbers(ChangeFilter(includeDrafts: false)), [1, 3])
        XCTAssertEqual(numbers(ChangeFilter(includeDrafts: true)), [1, 2, 3])
        XCTAssertEqual(numbers(ChangeFilter(mine: true, reviewRequested: false)), [1, 2])
        XCTAssertEqual(numbers(ChangeFilter(mine: false, reviewRequested: true)), [3])
        XCTAssertEqual(numbers(ChangeFilter(mine: false, reviewRequested: false)), [])
        let own = GitHubCodeHost.unseen(rows, in: have, login: "ada", ChangeFilter())
        XCTAssertEqual(own.map(\.mine), [true, true, false])
    }

    func testTokenUsesHTTP() async throws {
        final class Recorder: HTTPTransport, @unchecked Sendable {
            var last: URLRequest?
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                last = request
                return (Data(#"{"login":"ada","id":1}"#.utf8),
                        HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let http = Recorder()
        let h = GitHubCodeHost(owner: "acme", client: GitHubClient(commands: gh, http: http, token: "t0k"))
        _ = try await h.probe()
        XCTAssertEqual(http.last?.url?.absoluteString, "https://api.github.com/user")
        XCTAssertEqual(http.last?.value(forHTTPHeaderField: "Authorization"), "Bearer t0k")
        XCTAssertTrue(gh.calls.isEmpty)
    }

    func testDescriptor() throws {
        struct Secrets: SecretReader { func secret(_ key: String) -> String? { nil } }
        let env = ProviderEnvironment(http: NoHTTP(), commands: gh, secrets: Secrets())
        let made = try GitHubCodeHost.descriptor.make(AccountConfig(account: AccountID(provider: .github, id: "acme"),
                                                                    values: ["repos": "acme/app, acme/web,"]), env)
        XCTAssertEqual((made as? GitHubCodeHost)?.repoPaths, ["acme/app", "acme/web"])
        XCTAssertEqual(made.account, AccountID(provider: .github, id: "acme"))
        let spaced = try GitHubCodeHost.descriptor.make(AccountConfig(account: AccountID(provider: .github, id: "acme"),
                                                                      values: ["repos": " a/b , ,c/d "]), env)
        XCTAssertEqual((spaced as? GitHubCodeHost)?.repoPaths, ["a/b", "c/d"])
    }

    func testOldCursorStillDecodes() async throws {
        let path = "repos/acme/app/pulls?state=all&sort=updated&direction=desc&per_page=30"
        gh.on("GET", path, answer("304 Not Modified", "", etag: "x"))
        let page = try await host.poll(since: Cursor(rawValue: #"{"acme/app":{"etag":"x","at":0}}"#))
        XCTAssertTrue(page.events.isEmpty)
        XCTAssertEqual(gh.calls.last?.args.suffix(2), ["-H", "If-None-Match: x"])
        XCTAssertFalse(page.cursor.rawValue.contains("busy"))
    }

    func testAnswerRecordsBudget() async throws {
        gh.on("GET", "user", answer("200 OK", #"{"login":"ada","id":42,"name":""}"#, remaining: 120))
        _ = try await host.probe()
        let inWindow = Date(timeIntervalSince1970: 1_792_184_456 - 100)
        XCTAssertEqual(host.client.meter.lowest(now: inWindow)?.remaining, 120)
        XCTAssertEqual(host.client.meter.lowest(now: inWindow)?.limit, 5000)
        XCTAssertNil(host.client.meter.lowest(now: inWindow.addingTimeInterval(200)), "a past window is ignored")
    }

    func testChecksDropActionsAndMapStatus() async throws {
        let runs = #"{"check_runs":[{"name":"build","status":"completed","conclusion":"success","app":{"slug":"github-actions"},"html_url":"https://x/1"},{"name":"deploy","status":"completed","conclusion":"failure","app":{"slug":"vercel"},"html_url":"https://x/2","started_at":"2026-11-20T10:00:00Z","completed_at":"2026-11-20T10:01:00Z"}]}"#
        let status = #"{"state":"pending","statuses":[{"context":"ci/legacy","state":"pending","target_url":"https://x/3"}]}"#
        gh.on("GET", "repos/acme/app/commits/abc/check-runs?per_page=100", answer("200 OK", runs, etag: "\"c1\""))
        gh.on("GET", "repos/acme/app/commits/abc/status", answer("200 OK", status, etag: "\"s1\""))
        let list = try await host.checks(repo, sha: "abc")
        XCTAssertEqual(list.map(\.name), ["deploy", "ci/legacy"])
        XCTAssertEqual(list[0].app, "vercel")
        XCTAssertEqual(list[0].kind, .checkRun)
        XCTAssertEqual(list[0].state, .failure)
        XCTAssertEqual(list[0].conclusion, "failure")
        XCTAssertEqual(list[1].kind, .status)
        XCTAssertEqual(list[1].state, .pending)
        XCTAssertNil(list[1].app)
    }

    func testChecksStateMapping() {
        func run(_ status: String, _ conclusion: String?) -> CICheckState? {
            var c: [String: Any] = ["name": "x", "status": status]
            if let conclusion { c["conclusion"] = conclusion }
            return GitHubCodeHost.checkRun(c)?.state
        }
        XCTAssertEqual(run("queued", nil), .pending)
        XCTAssertEqual(run("in_progress", nil), .running)
        XCTAssertEqual(run("completed", "cancelled"), .cancelled)
        XCTAssertEqual(run("completed", "skipped"), .skipped)
        XCTAssertEqual(run("completed", "neutral"), .neutral)
        XCTAssertEqual(run("completed", "timed_out"), .failure)
        XCTAssertEqual(GitHubCodeHost.status(["context": "a", "state": "error"])?.state, .failure)
        XCTAssertEqual(GitHubCodeHost.status(["context": "a", "state": "success"])?.state, .success)
    }

    func testChecksUseETag() async throws {
        let runs = "repos/acme/app/commits/abc/check-runs?per_page=100"
        let status = "repos/acme/app/commits/abc/status"
        gh.on("GET", runs, answer("200 OK", #"{"check_runs":[{"name":"deploy","status":"completed","conclusion":"success","app":{"slug":"vercel"}}]}"#, etag: "\"c1\""),
              answer("304 Not Modified", "", etag: "\"c1\""))
        gh.on("GET", status, answer("200 OK", #"{"statuses":[]}"#, etag: "\"s1\""), answer("304 Not Modified", "", etag: "\"s1\""))
        let first = try await host.checks(repo, sha: "abc")
        let second = try await host.checks(repo, sha: "abc")
        XCTAssertEqual(first, second, "a 304 gives the cached answer")
        XCTAssertEqual(gh.calls.last?.args.suffix(2), ["-H", "If-None-Match: \"s1\""])
    }

    func testDescriptorHasGhCLI() throws {
        let cli = try XCTUnwrap(GitHubCodeHost.descriptor.cli)
        XCTAssertEqual(cli.binary, "gh")
        XCTAssertNil(cli.minVersion, "gh has no floor")
        XCTAssertEqual(cli.release, .homebrew(formula: "gh"))
        XCTAssertNil(cli.tokenEnv)
        XCTAssertEqual(Set(cli.passEnv).union(["PATH", "HOME", "LANG"]), Set(GitHubClient.environment.keys).union(cli.passEnv).union(["PATH", "HOME", "LANG"]))
        for key in cli.passEnv { XCTAssertTrue(["SHELL", "GH_TOKEN", "GITHUB_TOKEN", "GH_CONFIG_DIR", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "GNUPGHOME", "SSH_AUTH_SOCK"].contains(key)) }
        XCTAssertNotNil(cli.refusal(["auth", "token"], project: false))
        XCTAssertNotNil(cli.refusal(["run", "watch", "123"], project: false))
        XCTAssertNil(cli.refusal(["run", "view", "123"], project: false))
        XCTAssertEqual(cli.refusal(["skill", "install", "x"], project: false), .deniedCommand("skill"))
    }
}
