import XCTest
import OverSireCore
import OverSireTestKit
@testable import TrackerPlane

/// Recorded Plane answers, keyed by "METHOD path". Each request is kept.
final class RecordedPlane: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: (Int, String)] = [:]
    private(set) var requests: [URLRequest] = []

    private var pages: [String: [[String]]] = [:]
    /// Runs on each request, before the answer. It gets "METHOD path".
    var onRequest: (@Sendable (String) -> Void)?

    func on(_ method: String, _ path: String, status: Int = 200, _ body: String) {
        lock.withLock { answers[method + " " + path] = (status, body); pages[method + " " + path] = nil }
    }

    /// A cursor list: page n answers the cursor "c<n>", page 0 answers no cursor.
    func onPages(_ method: String, _ path: String, _ rows: [[String]]) {
        lock.withLock { pages[method + " " + path] = rows; answers[method + " " + path] = nil }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let key = (request.httpMethod ?? "GET") + " " + (request.url?.path(percentEncoded: false) ?? "")
        let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value
        onRequest?(key)
        let (status, body) = lock.withLock {
            requests.append(request)
            if let list = pages[key] {
                let n = cursor.flatMap { Int($0.dropFirst()) } ?? 0
                let more = n + 1 < list.count
                return (200, #"{"results":[\#(list[n].joined(separator: ","))],"next_page_results":\#(more),"next_cursor":"c\#(n + 1)"}"#)
            }
            return answers[key] ?? (404, #"{"detail":"no answer for \#(key)"}"#)
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func body(_ method: String, _ path: String) -> [String: Any]? {
        lock.withLock { requests.last { $0.httpMethod == method && $0.url?.path(percentEncoded: false) == path } }
            .flatMap { $0.httpBody }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

final class TrackerPlaneTests: XCTestCase {
    let ws = "/api/v1/workspaces/acme"
    var http: RecordedPlane!
    var plane: PlaneTracker!
    var project: ProjectRef { ProjectRef(account: plane.account, id: "P1", key: "ENG") }

    override func setUp() {
        http = RecordedPlane()
        plane = PlaneTracker(workspace: PlaneWorkspace(slug: "acme"), token: "tok", http: http)
        http.on("GET", "/api/v1/users/me/", #"{"id":"u1","display_name":"ada","email":"ada@x.dev"}"#)
        http.on("GET", "\(ws)/members/", #"[{"member":{"id":"u1","display_name":"Ada"}},{"member":{"id":"u2","display_name":"Bo"}}]"#)
        http.on("GET", "\(ws)/projects/", #"{"results":[{"id":"P1","name":"Engine","identifier":"ENG","archived_at":null},{"id":"P2","name":"Attic","identifier":"OLD","archived_at":"2026-01-01T00:00:00Z"}],"next_page_results":false}"#)
        http.on("GET", "\(ws)/projects/P1/states/", ##"{"results":[{"id":"s2","name":"Doing","color":"#F59E0B","group":"started","sequence":2},{"id":"s1","name":"Todo","color":"#888888","group":"unstarted","sequence":1}]}"##)
    }

    func testCapabilitiesAgreeWithProtocols() {
        let r = ProviderConformance.capabilities(plane!)
        XCTAssertTrue(r.passed, r.description)
    }

    func testWorkspaceURLs() throws {
        let ws = PlaneWorkspace(slug: "acme")
        XCTAssertEqual(ws.itemURL("ENG-4"), "https://app.plane.so/acme/browse/ENG-4/")
        XCTAssertEqual(ws.url, "https://app.plane.so/acme/")
        XCTAssertEqual(PlaneWorkspace(slug: "acme", host: "https://plane.example.com").itemURL("ENG-4"),
                       "https://plane.example.com/acme/browse/ENG-4/")
        let old = try JSONDecoder().decode(PlaneWorkspace.self, from: Data(#"{"slug":"acme"}"#.utf8))
        XCTAssertEqual(old.host, PlaneWorkspace.cloudHost)
    }

    func testActivityRows() {
        let names = ["u1": "Ada"]
        let states = [StatusOption(id: "s1", name: "Todo", color: "#888888", group: "unstarted"),
                      StatusOption(id: "s2", name: "In progress", color: "#F59E0B", group: "started")]
        XCTAssertEqual(PlaneTracker.change(["verb": "created"], names: names, states: states), .added)
        XCTAssertEqual(PlaneTracker.change(["verb": "updated", "field": "state", "old_value": "Todo", "new_value": NSNull(),
                                            "new_identifier": "s2"], names: names, states: states),
                       .status(from: "Todo", to: "In progress"))
        XCTAssertEqual(PlaneTracker.change(["verb": "updated", "field": "assignees", "new_value": "", "new_identifier": "u1"],
                                           names: names, states: states), .assigned("Ada"))
        XCTAssertEqual(PlaneTracker.change(["verb": "updated", "field": "priority", "old_value": "low", "new_value": "urgent"],
                                           names: names, states: states), .field(name: "Priority", from: "Low", to: "Urgent"))
        XCTAssertNil(PlaneTracker.change(["verb": "updated", "field": "description"], names: names, states: states))
    }

    // OVERSIRE-612: the editor re-appends the block as Markdown. Plane must give the same Markdown back.
    func testBlockMarkdownRoundTrips() {
        let block = "OverSire block ▾ (OverSire updates this part)\n\n- Status: working\n- PR: #12\n\nOverSire block ▴"
        let body = "Text before.\n\n" + block
        let once = PlaneMarkup.markdown(fromHTML: PlaneMarkup.html(fromMarkdown: body))
        XCTAssertEqual(once, body)
        XCTAssertEqual(PlaneMarkup.markdown(fromHTML: PlaneMarkup.html(fromMarkdown: once)), once)
        let id = "0b9f7c1e-1d2a-4c3b-8e4f-5a6b7c8d9e0f"
        let html = PlaneMarkup.html(fromMarkdown: "![a](\(id))")
        XCTAssertTrue(html.contains("<image-component") && html.contains(id), html)
        XCTAssertEqual(PlaneMarkup.markdown(fromHTML: html), "![](\(id))", "Plane keeps no alt text")
    }

    func testMarkup() {
        let names = ["u1": "Ada"]
        let html = #"<h2>Context</h2><p>Hi <mention-component entity_identifier="u1" entity_name="user_mention"></mention-component>, see <a href="https://x.dev">this</a> &amp; <strong>that</strong>.</p><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>one</p></li><li data-type="taskItem" data-checked="false"><p>two</p></li></ul><pre><code>let a = 1 &lt; 2</code></pre>"#
        let pmd = PlaneMarkup.markdown(fromHTML: html, mention: { names[$0] })
        XCTAssertTrue(pmd.contains("## Context") && pmd.contains("Hi @Ada, see [this](https://x.dev) & **that**."), "html to markdown \(pmd)")
        XCTAssertTrue(pmd.contains("- [x] one") && pmd.contains("- [ ] two") && pmd.contains("```\nlet a = 1 < 2\n```"), "tasks and code \(pmd)")
        let back = PlaneMarkup.html(fromMarkdown: pmd)
        XCTAssertTrue(back.contains(#"data-type="taskList""#) && back.contains("<h2>Context</h2>") && back.contains("&lt; 2"),
              "markdown to html \(back)")
        XCTAssertTrue(PlaneMarkup.markdown(fromHTML: PlaneMarkup.html(fromMarkdown: pmd)) == PlaneMarkup.markdown(fromHTML: back), "round trip")
        XCTAssertTrue(PlaneMarkup.html(fromMarkdown: "a <b> & c") == "<p>a &lt;b&gt; &amp; c</p>", "plain text is escaped")
        let planeTable = "<p>Work items</p><table><tbody><tr><th colspan=\"1\" rowspan=\"1\"><p>Plane</p></th><th><p>Repo</p></th></tr>"
            + "<tr><td><p>TREBI-286</p></td><td><p>Connector <code>internal/host</code></p><p>a|b</p></td></tr></tbody></table><p>After</p>"
        let tableMD = PlaneMarkup.markdown(fromHTML: planeTable)
        XCTAssertTrue(tableMD == "Work items\n\n| Plane | Repo |\n| --- | --- |\n| TREBI-286 | Connector `internal/host` a\\|b |\n\nAfter",
              "table to Markdown: \(tableMD)")
        let tableHTML = PlaneMarkup.html(fromMarkdown: tableMD)
        XCTAssertTrue(tableHTML.contains("<table><tbody><tr><th><p>Plane</p></th>") && tableHTML.contains("<td><p>Connector <code>internal/host</code> a|b</p></td>"),
              "table to HTML: \(tableHTML)")
        XCTAssertTrue(PlaneMarkup.markdown(fromHTML: tableHTML) == tableMD, "table round trip")
        let asset = "a246509a-505b-46c2-80a1-7e0dd05b475d"
        let imgMD = PlaneMarkup.markdown(fromHTML: "<p>See</p><image-component src=\"\(asset)\" width=\"200\"></image-component>")
        XCTAssertTrue(imgMD == "See\n\n![](\(asset))", "image to Markdown: \(imgMD)")
        let imgHTML = PlaneMarkup.html(fromMarkdown: imgMD)
        XCTAssertTrue(imgHTML.contains("<image-component src=\"\(asset)\"></image-component>"), "image to HTML: \(imgHTML)")
        XCTAssertTrue(PlaneMarkup.html(fromMarkdown: "![x](https://e.com/a.png)").contains("<img src=\"https://e.com/a.png\" alt=\"x\">"), "web image")
    }

    func testProbeProjectsAndStatuses() async throws {
        let me = try await plane.probe()
        XCTAssertEqual(me.person.id, "u1")
        XCTAssertEqual(me.person.name, "ada")
        let projects = try await plane.projects()
        XCTAssertEqual(projects.map(\.title), ["Attic", "Engine"])
        XCTAssertEqual(projects.first { $0.identifier == "OLD" }?.closed, true)
        XCTAssertEqual(projects.first { $0.identifier == "ENG" }?.ref, project)
        let statuses = try await plane.statuses(project)
        XCTAssertEqual(statuses.map(\.id), ["s1", "s2"], "sorted by sequence")
        XCTAssertEqual(http.requests.first?.value(forHTTPHeaderField: "X-Api-Key"), "tok")
    }

    func testItemsCompleteTheTree() async throws {
        // The list has only the sub-item. The index gives its parent, which loads alone.
        http.on("GET", "\(ws)/projects/P1/issues/", #"{"results":[{"id":"i2","name":"Child","sequence_id":2,"state":"s1","parent":"i1","priority":"high","assignees":[{"id":"u2"}],"labels":[{"name":"bug"}],"created_by":"u1","updated_at":"2026-10-16T10:00:00Z","last_activity_at":"2026-10-16T11:00:00Z","description_html":"<p>Hi</p>"}],"next_page_results":false}"#)
        http.on("GET", "\(ws)/projects/P1/issues/i1/", #"{"id":"i1","name":"Parent","sequence_id":1,"state":"s2","updated_at":"2026-10-15T10:00:00Z"}"#)
        let items = try await plane.items(project, since: nil, limit: 50)
        XCTAssertEqual(Set(items.map(\.key)), ["ENG-1", "ENG-2"])
        let child = try XCTUnwrap(items.first { $0.id == "i2" })
        XCTAssertEqual(child.parentId, "i1")
        XCTAssertEqual(child.assignees, ["Bo"])
        XCTAssertEqual(child.author, "Ada")
        XCTAssertEqual(child.labels, ["bug"])
        XCTAssertEqual(child.fields["Priority"], "High")
        XCTAssertEqual(child.body, "Hi")
        XCTAssertEqual(child.url, "https://app.plane.so/acme/browse/ENG-2/")
    }

    func testItemsKeepOneCopyOfEachId() async throws {
        // A write during a refresh moves a row, so two offset pages give it two times. The newest copy wins.
        http.on("GET", "\(ws)/projects/P1/issues/", #"{"results":[{"id":"i1","name":"New","sequence_id":1,"state":"s2","parent":"i2","last_activity_at":"2026-10-16T12:00:00Z"},{"id":"i2","name":"Parent","sequence_id":2,"state":"s1","last_activity_at":"2026-10-16T11:00:00Z"},{"id":"i1","name":"Old","sequence_id":1,"state":"s1","last_activity_at":"2026-10-16T10:00:00Z"}],"next_page_results":false}"#)
        let items = try await plane.items(project, since: nil, limit: 50)
        XCTAssertEqual(items.map(\.id), ["i1", "i2"])
        XCTAssertEqual(items.first?.title, "New")
        XCTAssertEqual(items.first?.parentId, "i2")
    }

    func testItemsLoadOnlyTheDelta() async throws {
        let list = "\(ws)/projects/P1/issues/"
        func row(_ id: String, _ n: Int, _ at: String) -> String {
            #"{"id":"\#(id)","name":"Item \#(n)","sequence_id":\#(n),"state":"s1","last_activity_at":"\#(at)"}"#
        }
        http.on("GET", list, #"{"results":[\#(row("i1", 1, "2026-10-16T10:00:00Z")),\#(row("i2", 2, "2026-10-16T09:00:00Z"))],"next_page_results":false}"#)
        _ = try await plane.items(project, since: nil, limit: 50)
        let fullLists = { self.http.requests.filter { $0.url?.path() == list && $0.url?.query()?.contains("expand") == true }.count }
        XCTAssertEqual(fullLists(), 1)

        // i2 changed, i3 is new and i1 is gone. Only i2 and i3 load.
        plane.indexMaxAge = 0
        http.on("GET", list, #"{"results":[\#(row("i3", 3, "2026-10-16T12:00:00Z")),\#(row("i2", 2, "2026-10-16T11:00:00Z"))],"next_page_results":false}"#)
        http.on("GET", "\(list)i2/", row("i2", 2, "2026-10-16T11:00:00Z"))
        http.on("GET", "\(list)i3/", row("i3", 3, "2026-10-16T12:00:00Z"))
        let items = try await plane.items(project, since: nil, limit: 50)
        XCTAssertEqual(Set(items.map(\.key)), ["ENG-2", "ENG-3"])
        XCTAssertEqual(fullLists(), 1, "no full list between the full refreshes")
        XCTAssertEqual(Set(http.requests.compactMap { $0.url?.path() }.filter { $0.hasSuffix("i2/") || $0.hasSuffix("i3/") }),
                       ["\(list)i2/", "\(list)i3/"])
    }

    func testCommentMovesActivityAndReloadsTheItem() async throws {
        // A comment moves last_activity_at but not updated_at. The index must see it.
        let list = "\(ws)/projects/P1/issues/"
        func row(_ at: String) -> String {
            #"{"id":"i1","name":"Item 1","sequence_id":1,"state":"s1","updated_at":"2026-10-16T09:00:00Z","last_activity_at":"\#(at)"}"#
        }
        http.on("GET", list, #"{"results":[\#(row("2026-10-16T09:00:00Z"))],"next_page_results":false}"#)
        let first = try await plane.items(project, since: nil, limit: 50)
        XCTAssertEqual(first.first?.activityAt, ISO8601DateFormatter().date(from: "2026-10-16T09:00:00Z"))

        plane.indexMaxAge = 0
        http.on("GET", list, #"{"results":[\#(row("2026-10-16T10:00:00Z"))],"next_page_results":false}"#)
        http.on("GET", "\(list)i1/", row("2026-10-16T10:00:00Z"))
        let items = try await plane.items(project, since: nil, limit: 50)
        XCTAssertTrue(http.requests.contains { $0.url?.path() == "\(list)i1/" }, "i1 loads again")
        XCTAssertEqual(items.first?.activityAt, ISO8601DateFormatter().date(from: "2026-10-16T10:00:00Z"))
    }

    // MARK: Open items over the limit (OVERSIRE-457)

    private func row(_ n: Int, _ state: String, _ at: String) -> String {
        #"{"id":"i\#(n)","name":"Item \#(n)","sequence_id":\#(n),"state":"\#(state)","last_activity_at":"\#(at)"}"#
    }

    private func closedStates() {
        http.on("GET", "\(ws)/projects/P1/states/", ##"{"results":[{"id":"s1","name":"Todo","color":"#888888","group":"unstarted","sequence":1},{"id":"s2","name":"Doing","color":"#F59E0B","group":"started","sequence":2},{"id":"s3","name":"Done","color":"#46A758","group":"completed","sequence":3},{"id":"s4","name":"Cancelled","color":"#9AA4BC","group":"cancelled","sequence":4}]}"##)
    }

    private var expandLists: Int {
        http.requests.filter { $0.url?.path() == "\(ws)/projects/P1/issues/" && $0.url?.query()?.contains("expand") == true }.count
    }

    func testItemsHoldEachOpenItemOverTheLimit() async throws {
        closedStates()
        http.onPages("GET", "\(ws)/projects/P1/issues/", [[
            row(1, "s3", "2026-10-16T12:00:00Z"), row(2, "s3", "2026-10-16T11:00:00Z"), row(3, "s3", "2026-10-10T10:00:00Z"),
            row(4, "s2", "2026-10-09T10:00:00Z"), row(5, "s1", "2026-10-01T10:00:00Z"), row(6, "s4", "2026-10-08T10:00:00Z"),
        ]])
        let items = try await plane.items(project, since: nil, limit: 2)
        XCTAssertEqual(Set(items.map(\.key)), ["ENG-1", "ENG-2", "ENG-4", "ENG-5"], "the limit, plus each open item")
    }

    func testItemsPageToTheLastOpenItem() async throws {
        closedStates()
        // 250 rows in 3 pages. The only old open item is on the last page.
        let rows = (1...250).map { n in row(n, n == 250 ? "s1" : "s3", n == 250 ? "2026-01-01T00:00:00Z" : "2026-10-16T10:00:00Z") }
        http.onPages("GET", "\(ws)/projects/P1/issues/", [Array(rows[0..<100]), Array(rows[100..<200]), Array(rows[200...])])
        let items = try await plane.items(project, since: nil, limit: 2)
        XCTAssertTrue(items.contains { $0.key == "ENG-250" })
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(expandLists, 3, "the list pages to the last open item")
    }

    func testItemsStopAtThePageWithTheLastWantedItem() async throws {
        closedStates()
        let rows = (1...250).map { n in row(n, n == 3 ? "s2" : "s3", n == 3 ? "2026-01-01T00:00:00Z" : "2026-10-16T10:00:00Z") }
        http.onPages("GET", "\(ws)/projects/P1/issues/", [Array(rows[0..<100]), Array(rows[100..<200]), Array(rows[200...])])
        let items = try await plane.items(project, since: nil, limit: 2)
        XCTAssertTrue(items.contains { $0.key == "ENG-3" })
        XCTAssertEqual(expandLists, 1, "all wanted rows are on page 1")
    }

    func testOpenItemsLoadAgainOnlyWhenTheyChange() async throws {
        closedStates()
        let list = "\(ws)/projects/P1/issues/"
        http.on("GET", list, #"{"results":[\#(row(1, "s3", "2026-10-16T12:00:00Z")),\#(row(2, "s1", "2026-10-01T10:00:00Z"))],"next_page_results":false}"#)
        _ = try await plane.items(project, since: nil, limit: 1)
        plane.indexMaxAge = 0
        let before = http.requests.count
        let quiet = try await plane.items(project, since: nil, limit: 1)
        XCTAssertEqual(Set(quiet.map(\.key)), ["ENG-1", "ENG-2"])
        let calls = http.requests.dropFirst(before)
        XCTAssertFalse(calls.contains { $0.url?.query()?.contains("expand") == true }, "no load when nothing changed")

        http.on("GET", list, #"{"results":[\#(row(1, "s3", "2026-10-16T12:00:00Z")),\#(row(2, "s1", "2026-10-17T10:00:00Z"))],"next_page_results":false}"#)
        http.on("GET", "\(list)i2/", row(2, "s1", "2026-10-17T10:00:00Z"))
        let mark = http.requests.count
        _ = try await plane.items(project, since: nil, limit: 1)
        let loads = http.requests.dropFirst(mark).filter { $0.url?.query()?.contains("expand") == true }.compactMap { $0.url?.path() }
        XCTAssertEqual(loads, ["\(list)i2/"], "only the changed open item loads")
    }

    func testItemsUseTheLimitWhenStatesFail() async throws {
        http.on("GET", "\(ws)/projects/P1/states/", status: 500, #"{"detail":"down"}"#)
        http.on("GET", "\(ws)/projects/P1/issues/", #"{"results":[\#(row(1, "s3", "2026-10-16T12:00:00Z")),\#(row(2, "s1", "2026-10-01T10:00:00Z"))],"next_page_results":false}"#)
        let items = try await plane.items(project, since: nil, limit: 1)
        XCTAssertEqual(items.map(\.key), ["ENG-1"])
    }

    func testWantedCountsAnUnknownStateAsOpen() {
        let at = { (d: Double) in Date(timeIntervalSince1970: d) }
        let index = [ItemStub(id: "new", parentId: nil, stateId: "done", activityAt: at(3)),
                     ItemStub(id: "x", parentId: nil, stateId: "sX", activityAt: at(2)),
                     ItemStub(id: "none", parentId: nil, stateId: nil, activityAt: at(1)),
                     ItemStub(id: "old", parentId: nil, stateId: "done", activityAt: at(0))]
        XCTAssertEqual(PlaneTracker.wanted(index, closed: ["done"], limit: 1, since: nil).map(\.id), ["new", "x", "none"])
        XCTAssertEqual(PlaneTracker.wanted(index, closed: nil, limit: 1, since: nil).map(\.id), ["new"])
        XCTAssertEqual(PlaneTracker.wanted(index, closed: ["done"], limit: 1, since: at(2)).map(\.id), ["new", "x"])
    }

    func testListKeepsThePageSize() async throws {
        // The cursor holds the page number. A smaller last page would read the wrong rows.
        let path = "\(ws)/projects/P1/issues/"
        http.onPages("GET", path, [(1...100).map { row($0, "s1", "2026-10-16T12:00:00Z") }, (101...150).map { row($0, "s1", "2026-10-16T12:00:00Z") }])
        let rows = try await plane.api.list(path, max: 120)
        XCTAssertEqual(rows.count, 120)
        let sizes = http.requests.compactMap { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "per_page" }?.value }
        XCTAssertEqual(sizes, ["100", "100"])
    }

    func testListStopsWhenDone() async throws {
        let path = "\(ws)/projects/P1/issues/"
        http.onPages("GET", path, [[row(1, "s1", "2026-10-16T12:00:00Z")], [row(2, "s1", "2026-10-16T12:00:00Z")], [row(3, "s1", "2026-10-16T12:00:00Z")]])
        let rows = try await plane.api.list(path, max: 500) { _ in true }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(http.requests.count, 1)
        let all = try await plane.api.list(path, max: 500)
        XCTAssertEqual(all.count, 3)
    }

    func testItemsKeepAChangedItemBelowTheListDepth() async throws {
        // Plane sorts the list by creation, not by activity. i1 is the oldest item and has the newest activity.
        let list = "\(ws)/projects/P1/issues/"
        func page(_ at: (Int) -> String) -> String {
            let rows = (1...15).reversed().map { n in
                #"{"id":"i\#(n)","name":"Item \#(n)","sequence_id":\#(n),"state":"s1","last_activity_at":"\#(at(n))"}"#
            }
            return #"{"results":[\#(rows.joined(separator: ","))],"next_page_results":false}"#
        }
        http.on("GET", list, page { _ in "2026-10-16T09:00:00Z" })
        _ = try await plane.items(project, since: nil, limit: 50)

        // Five items changed, so they load from the list. The list stops at row 14, before i1.
        plane.indexMaxAge = 0
        http.on("GET", list, page { n in n == 1 ? "2026-10-16T12:00:00Z" : n >= 12 ? "2026-10-16T11:00:00Z" : "2026-10-16T09:00:00Z" })
        http.on("GET", "\(list)i1/", #"{"id":"i1","name":"Item 1","sequence_id":1,"state":"s1","last_activity_at":"2026-10-16T12:00:00Z"}"#)
        let items = try await plane.items(project, since: nil, limit: 50)
        XCTAssertEqual(items.count, 15)
        XCTAssertEqual(items.first { $0.id == "i1" }?.activityAt, ISO8601DateFormatter().date(from: "2026-10-16T12:00:00Z"))
        XCTAssertTrue(http.requests.contains { $0.url?.path() == "\(list)i1/" }, "i1 loads alone")
        XCTAssertTrue(http.requests.filter { $0.url?.query()?.contains("expand") == true && $0.url?.path() == list }
            .allSatisfy { $0.url?.query()?.contains("order_by=-updated_at") == true })
    }

    func testWritesMakePlaneJSON() async throws {
        let ref = ItemRef(project: project, id: "i1", key: "ENG-1", url: URL(string: "https://app.plane.so/acme/browse/ENG-1/")!)
        http.on("PATCH", "\(ws)/projects/P1/issues/i1/", "{}")
        try await plane.update(ref, ItemPatch(title: "New", status: "s2", bodyMarkdown: "**b**"))
        let body = try XCTUnwrap(http.body("PATCH", "\(ws)/projects/P1/issues/i1/"))
        XCTAssertEqual(body["name"] as? String, "New")
        XCTAssertEqual(body["state"] as? String, "s2")
        XCTAssertEqual(body["description_html"] as? String, "<p><strong>b</strong></p>")

        http.on("POST", "\(ws)/projects/P1/issues/", #"{"id":"i9","sequence_id":9}"#)
        let made = try await plane.create(ItemDraft(title: "T", bodyMarkdown: nil, status: nil, priority: "low"), in: project)
        XCTAssertEqual(made.key, "ENG-9")
        XCTAssertEqual(http.body("POST", "\(ws)/projects/P1/issues/")?["priority"] as? String, "low")

        http.on("GET", "\(ws)/projects/P1/issues/i1/", #"{"id":"i1","assignees":["u2"]}"#)
        try await plane.assignMe(ref)
        XCTAssertEqual(http.body("PATCH", "\(ws)/projects/P1/issues/i1/")?["assignees"] as? [String], ["u2", "u1"])
    }

    func testParseItemCreatedAtAndDates() async throws {
        http.on("GET", "\(ws)/projects/P1/issues/", #"{"results":[{"id":"i1","name":"One","sequence_id":1,"state":"s1","created_at":"2026-10-16T10:00:00.123456Z","start_date":"2026-11-01","target_date":"2026-11-30","updated_at":"2026-10-16T10:00:00Z"},{"id":"i2","name":"Two","sequence_id":2,"state":"s1","created_at":null,"target_date":null,"updated_at":"2026-10-16T10:00:00Z"}],"next_page_results":false}"#)
        let items = try await plane.items(project, since: nil, limit: 50)
        let one = try XCTUnwrap(items.first { $0.id == "i1" })
        XCTAssertNotNil(one.createdAt)
        XCTAssertEqual(one.startDate, "2026-11-01")
        XCTAssertEqual(one.dueDate, "2026-11-30")
        let two = try XCTUnwrap(items.first { $0.id == "i2" })
        XCTAssertNil(two.createdAt)
        XCTAssertNil(two.dueDate)
    }

    func testPatchDatesFields() async throws {
        http.on("PATCH", "\(ws)/projects/P1/issues/i1/", "{}")
        try await plane.update(ref, ItemPatch(startDate: "2026-11-01", dueDate: ""))
        let body = try XCTUnwrap(http.body("PATCH", "\(ws)/projects/P1/issues/i1/"))
        XCTAssertEqual(body["start_date"] as? String, "2026-11-01")
        XCTAssertTrue(body["target_date"] is NSNull)
        http.on("POST", "\(ws)/projects/P1/issues/", #"{"id":"i9","sequence_id":9}"#)
        _ = try await plane.create(ItemDraft(title: "T", dueDate: "2026-12-01"), in: project)
        XCTAssertEqual(http.body("POST", "\(ws)/projects/P1/issues/")?["target_date"] as? String, "2026-12-01")
    }

    func testEstimateIsUnsupported() async throws {
        XCTAssertFalse(plane.capabilities.contains(.estimate))
        do {
            try await plane.update(ref, ItemPatch(estimate: "M"))
            XCTFail("no throw")
        } catch ProviderError.unsupported(let c) { XCTAssertEqual(c, .estimate) }
        do {
            _ = try await plane.create(ItemDraft(title: "T", estimate: "M"), in: project)
            XCTFail("no throw")
        } catch ProviderError.unsupported(let c) { XCTAssertEqual(c, .estimate) }
        XCTAssertTrue(http.requests.filter { $0.httpMethod != "GET" }.isEmpty)
    }

    // MARK: The index after an item write (OVERSIRE-540)

    private var list: String { "\(ws)/projects/P1/issues/" }
    private var ref: ItemRef { ItemRef(project: project, id: "i1", key: "ENG-1", url: URL(string: "https://app.plane.so/acme/browse/ENG-1/")!) }
    private var indexReads: Int { http.requests.filter { $0.url?.path() == list && $0.url?.query()?.contains("last_activity_at") == true }.count }

    private func seedList(_ title: String = "One") {
        http.on("GET", list, #"{"results":[{"id":"i1","name":"\#(title)","sequence_id":1,"state":"s1","last_activity_at":"2026-10-16T10:00:00Z"}],"next_page_results":false}"#)
    }

    func testCreateClearsTheIndex() async throws {
        seedList()
        _ = try await plane.items(project, since: nil, limit: 50)
        http.on("POST", list, #"{"id":"i2","sequence_id":2}"#)
        _ = try await plane.create(ItemDraft(title: "Two"), in: project)
        http.on("GET", list, #"{"results":[{"id":"i2","name":"Two","sequence_id":2,"state":"s1","last_activity_at":"2026-10-16T11:00:00Z"},{"id":"i1","name":"One","sequence_id":1,"state":"s1","last_activity_at":"2026-10-16T10:00:00Z"}],"next_page_results":false}"#)
        http.on("GET", "\(list)i2/", #"{"id":"i2","name":"Two","sequence_id":2,"state":"s1","last_activity_at":"2026-10-16T11:00:00Z"}"#)
        let items = try await plane.items(project, since: nil, limit: 50)
        XCTAssertEqual(Set(items.map(\.id)), ["i1", "i2"])
    }

    func testUpdateClearsTheIndex() async throws {
        seedList()
        _ = try await plane.items(project, since: nil, limit: 50)
        let before = indexReads
        http.on("PATCH", "\(list)i1/", "{}")
        try await plane.update(ref, ItemPatch(title: "Changed"))
        seedList("Changed")
        http.on("GET", "\(list)i1/", #"{"id":"i1","name":"Changed","sequence_id":1,"state":"s1","last_activity_at":"2026-10-16T12:00:00Z"}"#)
        _ = try await plane.items(project, since: nil, limit: 50)
        XCTAssertEqual(indexReads, before + 1, "the index loads again within 10 s")
    }

    func testEachItemWriteClearsTheIndex() async throws {
        let other = ItemRef(project: project, id: "i2", key: "ENG-2", url: URL(string: "https://app.plane.so/acme/browse/ENG-2/")!)
        let intake = IntakeItem(id: "n1", workItemId: "w1", name: "Ask", priority: nil, createdAt: Date(), author: nil, source: nil)
        for (name, path) in [("POST", list), ("PATCH", "\(list)i1/"), ("POST", "\(list)i1/comments/"), ("POST", "\(list)i1/links/"),
                             ("POST", "\(ws)/projects/P1/intake-issues/"), ("PATCH", "\(ws)/projects/P1/intake-issues/w1/")] {
            http.on(name, path, #"{"id":"i2","sequence_id":2}"#)
        }
        http.on("POST", "\(ws)/projects/P1/work-items/i1/relations/", "{}")
        http.on("DELETE", "\(ws)/projects/P1/intake-issues/w1/", "{}")
        http.on("GET", "\(list)i1/", #"{"id":"i1","assignees":["u2"]}"#)
        let writes: [(String, () async throws -> Void)] = [
            ("create", { _ = try await self.plane.create(ItemDraft(title: "T"), in: self.project) }),
            ("update", { try await self.plane.update(self.ref, ItemPatch(title: "T")) }),
            ("assignMe", { try await self.plane.assignMe(self.ref) }),
            ("comment", { try await self.plane.comment(self.ref, markdown: "Hi") }),
            ("setDescription", { try await self.plane.setDescription(self.ref, html: "<p>x</p>") }),
            ("createIntake", { _ = try await self.plane.createIntake(ItemDraft(title: "T"), in: self.project) }),
            ("triage", { try await self.plane.triage(intake, in: self.project, .delete) }),
            ("setIntakeDescription", { try await self.plane.setIntakeDescription(self.project, workItem: "w1", html: "<p>x</p>") }),
            ("apply", { try await self.plane.apply(RelationPatch(add: [ItemRelation(kind: .blocks, item: other)]), to: self.ref) }),
            ("addLink", { try await self.plane.addLink(self.ref, url: URL(string: "https://example.com")!, title: "Spec") }),
            ("attach", { _ = try await self.plane.attach(AttachmentUpload(name: "a.png", mimeType: "image/png", data: Data([1])), to: self.ref) }),
        ]
        seedList()
        for (name, write) in writes {
            _ = try await plane.index(project)
            XCTAssertNotNil(plane.indexCache["P1"], "\(name): the index is cached")
            try? await write()
            XCTAssertNil(plane.indexCache["P1"], "\(name): the index is dropped")
        }
    }

    func testFailedWriteClearsTheIndex() async throws {
        seedList()
        _ = try await plane.index(project)
        http.on("PATCH", "\(list)i1/", status: 500, #"{"detail":"boom"}"#)
        do { try await plane.update(ref, ItemPatch(title: "T")); XCTFail("no error") } catch {}
        XCTAssertNil(plane.indexCache["P1"])
    }

    func testCreateLabelKeepsTheIndex() async throws {
        seedList()
        _ = try await plane.index(project)
        http.on("POST", "\(ws)/projects/P1/labels/", ##"{"id":"l1","name":"bug","color":"#ff0000"}"##)
        _ = try? await plane.createLabel("bug", color: "#ff0000", in: project)
        XCTAssertNotNil(plane.indexCache["P1"])
    }

    func testIndexReadDuringAWriteIsNotKept() async throws {
        seedList()
        let plane = self.plane!, project = self.project, list = self.list
        http.onRequest = { key in if key == "GET \(list)" { plane.dropIndex(project) } }
        let stubs = try await plane.index(project)
        XCTAssertEqual(stubs.map(\.id), ["i1"])
        XCTAssertNil(plane.indexCache["P1"])
    }

    func testFailedIndexReadUsesTheLastIndex() async throws {
        closedStates()
        let v2 = "/api/v2/workspaces/acme/projects/P1/work-items/"
        http.on("GET", list, #"{"results":[\#(row(1, "s3", "2026-10-16T12:00:00Z")),\#(row(2, "s2", "2026-10-01T10:00:00Z"))],"next_page_results":false}"#)
        http.on("GET", v2, #"{"data":[{"id":"i2","module_ids":["m1"]}],"next":null,"previous":null,"total_count":1,"pagination":{"style":"offset"}}"#)
        _ = try await plane.items(project, since: nil, limit: 1)
        plane.indexMaxAge = 0
        http.on("GET", list, status: 504, #"{"detail":"timeout"}"#)
        let items = try await plane.items(project, since: nil, limit: 1)
        let open = items.first { $0.key == "ENG-2" }
        XCTAssertNotNil(open, "the old open item stays")
        XCTAssertEqual(open?.epicId?.rawValue, "m1")
    }

    func testFailedIndexReadWithNoLastIndexThrows() async throws {
        http.on("GET", list, status: 504, #"{"detail":"timeout"}"#)
        do { _ = try await plane.index(project); XCTFail("no error") } catch {}
    }

    func testIntake() async throws {
        http.on("GET", "/api/v2/workspaces/acme/projects/P1/intake-issues/", #"{"data":[{"id":"n1","work_item_id":"w1","name":"Ask","priority":"none","created_by_id":"u2","created_at":"2026-10-16T09:00:00Z"}]}"#)
        let list = try await plane.intake(project)
        XCTAssertEqual(list.map(\.name), ["Ask"])
        XCTAssertNil(list[0].priority)
        XCTAssertEqual(list[0].author, "Bo")
        http.on("PATCH", "\(ws)/projects/P1/intake-issues/w1/status/", "{}")
        try await plane.triage(list[0], in: project, .duplicate(of: "i1"))
        let body = http.body("PATCH", "\(ws)/projects/P1/intake-issues/w1/status/")
        XCTAssertEqual(body?["status"] as? Int, 2)
        XCTAssertEqual(body?["duplicate_to"] as? String, "i1")

        http.on("PATCH", "\(ws)/projects/P1/issues/w1/", "{}")
        http.on("POST", "\(ws)/projects/P1/work-items/w1/relations/", "{}")
        let blocker = ItemRef(project: project, id: "i7", key: "ENG-7", url: URL(string: "https://x/ENG-7")!)
        try await plane.triage(list[0], in: project, .update(IntakeEdit(patch: ItemPatch(priority: "high", bodyMarkdown: "**new**"),
                                                                         relations: [ItemRelation(kind: .blockedBy, item: blocker)])))
        let patch = http.body("PATCH", "\(ws)/projects/P1/issues/w1/")
        XCTAssertEqual(patch?["priority"] as? String, "high")
        XCTAssertEqual(patch?["description_html"] as? String, "<p><strong>new</strong></p>")
        let rel = http.body("POST", "\(ws)/projects/P1/work-items/w1/relations/")
        XCTAssertEqual(rel?["relation_type"] as? String, "blocked_by")
        XCTAssertEqual(rel?["issues"] as? [String], ["i7"])
    }

    func testIntakeStatusesQuery() async throws {
        let list = "/api/v2/workspaces/acme/projects/P1/intake-issues/"
        http.on("GET", list, #"{"data":[{"id":"n2","work_item_id":"w2","name":"Later","created_at":"2026-10-16T09:00:00Z","status":0,"snoozed_till":"2026-11-25T09:00:00Z"}]}"#)
        let items = try await plane.intake(project, statuses: [.snoozed])
        XCTAssertEqual(items.map(\.name), ["Later"])
        XCTAssertEqual(items[0].status, .snoozed)
        XCTAssertEqual(items[0].snoozedUntil, parseISO("2026-11-25T09:00:00Z"))
        let queries = http.requests.compactMap { $0.url }.filter { $0.path(percentEncoded: false).hasSuffix("/intake-issues/") }
            .map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
        XCTAssertEqual(queries.count, 1, "one read for the snoozed status only")
        guard queries.count == 1 else { return }
        XCTAssertEqual(queries[0].first { $0.name == "status" }?.value, "0")
        XCTAssertTrue(queries[0].first { $0.name == "fields" }?.value?.contains("snoozed_till") == true)
        let both = try await plane.intake(project, statuses: [.pending, .snoozed])
        XCTAssertEqual(both.count, 2, "one read for each status")
    }

    /// A comment on the work item of a pending intake item uses the plain comment route. Only a recorded call from a live Plane can prove that Plane accepts it.
    func testCommentOnAPendingIntakeItemUsesTheCommentRoute() async throws {
        http.on("POST", "\(ws)/projects/P1/issues/w1/comments/", "{}")
        let ref = ItemRef(project: project, id: "w1", key: "ENG-1", url: URL(string: "https://x/ENG-1")!)
        try await plane.comment(ref, markdown: "Declined: out of scope.")
        XCTAssertEqual(http.body("POST", "\(ws)/projects/P1/issues/w1/comments/")?["comment_html"] as? String, "<p>Declined: out of scope.</p>")
    }

    // One listing gives all pending bodies, for Groom. A row with no description_html is left out.
    func testIntakeDetailsListsThePendingBodies() async throws {
        http.on("GET", "\(ws)/projects/P1/intake-issues/", #"""
            {"results":[{"issue":"w1","status":-2,"issue_detail":{"sequence_id":12,"description_html":"<p><strong>Two</strong> shots</p>","labels":["l1"]}},
                        {"issue":"w2","status":1,"issue_detail":{"sequence_id":13,"description_html":"<p>Accepted</p>","labels":[]}},
                        {"issue":"w3","status":-2,"issue_detail":{"sequence_id":14}}],"next_page_results":false}
            """#)
        http.on("GET", "\(ws)/projects/P1/labels/", ##"[{"id":"l1","name":"bug","color":"#EF4444"}]"##)
        let d = try await plane.intakeDetails(project)
        XCTAssertEqual(d.keys.sorted(), ["w1"])
        XCTAssertEqual(d["w1"]?.body, "**Two** shots")
        XCTAssertEqual(d["w1"]?.sequence, 12)
        XCTAssertEqual(d["w1"]?.labels, ["bug"])
    }

    // MARK: Pending intake items (OVERSIRE-456)

    static let pendingBody = #"{"error":"Work item is pending intake","error_code":"WORK_ITEM_PENDING_INTAKE","intake_status":-2}"#

    /// A child item that has the pending intake item w9 as parent.
    private func childOfPending() {
        let list = "\(ws)/projects/P1/issues/"
        http.on("GET", list, #"{"results":[{"id":"i2","name":"Child","sequence_id":2,"state":"s1","parent":"w9","last_activity_at":"2026-10-16T11:00:00Z"}],"next_page_results":false}"#)
        http.on("GET", list + "w9/", status: 404, Self.pendingBody)
    }

    private func parentGets() -> Int {
        http.requests.filter { $0.url?.path() == "\(ws)/projects/P1/issues/w9/" }.count
    }

    func testPendingIntakeIsAProviderError() async {
        http.on("GET", "\(ws)/projects/P1/labels/", status: 404, Self.pendingBody)
        do { _ = try await plane.labels(project); XCTFail("no error") } catch {
            XCTAssertEqual(error as? ProviderError, .vendor(code: ProviderError.pendingIntake, message: "Work item is pending intake"))
            XCTAssertEqual((error as? ProviderError)?.isPendingIntake, true)
        }
        http.on("GET", "\(ws)/projects/P1/labels/", status: 404, #"{"detail":"Not found"}"#)
        do { _ = try await plane.labels(project); XCTFail("no error") } catch {
            XCTAssertEqual(error as? ProviderError, .notFound)
        }
    }

    func testPendingIntakeItemLoadsOnce() async throws {
        childOfPending()
        plane.indexMaxAge = 0
        for _ in 0..<2 {
            let items = try await plane.items(project, since: nil, limit: 50)
            XCTAssertEqual(items.map(\.key), ["ENG-2"], "the pending parent is no item")
        }
        XCTAssertEqual(parentGets(), 1)
    }

    func testIntakeListFeedsTheMemory() async throws {
        childOfPending()
        http.on("GET", "/api/v2/workspaces/acme/projects/P1/intake-issues/", #"{"data":[{"id":"n9","work_item_id":"w9","name":"Ask","created_at":"2026-10-16T09:00:00Z"}]}"#)
        _ = try await plane.intake(project)
        _ = try await plane.items(project, since: nil, limit: 50)
        XCTAssertEqual(parentGets(), 0, "the intake list tells that w9 is pending")
    }

    func testAcceptClearsThePendingMemory() async throws {
        childOfPending()
        http.on("GET", "/api/v2/workspaces/acme/projects/P1/intake-issues/", #"{"data":[{"id":"n9","work_item_id":"w9","name":"Ask","created_at":"2026-10-16T09:00:00Z"}]}"#)
        let list = try await plane.intake(project)
        http.on("PATCH", "\(ws)/projects/P1/intake-issues/w9/status/", "{}")
        try await plane.triage(list[0], in: project, .accept)
        http.on("GET", "\(ws)/projects/P1/issues/w9/", #"{"id":"w9","name":"Parent","sequence_id":9,"state":"s1","last_activity_at":"2026-10-16T12:00:00Z"}"#)
        let items = try await plane.items(project, since: nil, limit: 50)
        XCTAssertEqual(parentGets(), 1)
        XCTAssertEqual(Set(items.map(\.key)), ["ENG-2", "ENG-9"])
    }

    func testRefIgnoresPendingIntake() async throws {
        let a = ItemRef(project: project, id: "a", key: "ENG-1", url: URL(string: "https://x/ENG-1")!)
        http.on("GET", "\(ws)/projects/P1/work-items/a/relations/", #"{"blocked_by":["w9"]}"#)
        http.on("GET", "\(ws)/projects/P1/work-items/w9/", status: 404, Self.pendingBody)
        let rels = try await plane.relations(of: a)
        XCTAssertTrue(rels.isEmpty, "a pending item is dropped, with no error")
    }

    func testErrorsMapToProviderErrors() async {
        for (status, want) in [(401, ProviderError.unauthorized), (403, .forbidden), (404, .notFound)] {
            http.on("GET", "\(ws)/projects/P1/labels/", status: status, "{}")
            do { _ = try await plane.labels(project); XCTFail("no error for \(status)") }
            catch { XCTAssertEqual(error as? ProviderError, want) }
        }
        http.on("GET", "\(ws)/projects/P1/labels/", status: 500, #"{"detail":"boom"}"#)
        do { _ = try await plane.labels(project); XCTFail("no error") }
        catch { XCTAssertEqual(error as? ProviderError, .vendor(code: "500", message: "Plane: boom")) }
    }

    func testWebhooks() async throws {
        let hooks = "/api/v2/workspaces/acme/webhooks/"
        http.on("POST", hooks, #"{"id":"h1","secret_key":"s3cret"}"#)
        let made = try await plane.register(url: URL(string: "https://relay.dev/plane/acme")!)
        XCTAssertEqual(made.secret, "s3cret")
        XCTAssertEqual(http.body("POST", hooks)?["scopes"] as? [String], PlaneTracker.hookScopes)
        http.on("GET", hooks, #"{"data":[{"id":"h1","url":"https://relay.dev/plane/acme","is_active":false}]}"#)
        let list = try await plane.webhooks()
        XCTAssertEqual(list.first?.active, false)
        try await plane.unregister("gone")   // not found counts as done
    }

    func testPollSetsABaselineThenGivesDeltas() async throws {
        let issues = "\(ws)/projects/P1/issues/"
        http.on("GET", issues, #"{"results":[{"id":"i1","name":"A","sequence_id":1,"created_at":"2026-10-16T08:00:00Z","updated_at":"2026-10-16T10:00:00Z"}]}"#)
        let first = try await plane.poll(since: nil)
        XCTAssertTrue(first.events.isEmpty, "the first poll sets the baseline")

        http.on("GET", issues, #"{"results":[{"id":"i2","name":"B","sequence_id":2,"created_at":"2026-10-16T11:00:00Z","updated_at":"2026-10-16T11:00:00Z"},{"id":"i1","name":"A","sequence_id":1,"created_at":"2026-10-16T08:00:00Z","updated_at":"2026-10-16T10:30:00Z"},{"id":"i0","name":"Z","sequence_id":3,"created_at":"2026-10-16T08:00:00Z","updated_at":"2026-10-16T09:00:00Z"}]}"#)
        let second = try await plane.poll(since: first.cursor)
        XCTAssertEqual(second.events.map(\.action), ["updated", "created"])
        XCTAssertEqual(second.events.last?.subject, .item(ItemRef(project: project, id: "i2", key: "ENG-2",
                                                                    url: URL(string: "https://app.plane.so/acme/browse/ENG-2/")!)))
        XCTAssertEqual(second.events.last?.summary?.title, "B")

        let third = try await plane.poll(since: second.cursor)
        XCTAssertTrue(third.events.isEmpty, "no repeats")
        XCTAssertFalse(http.requests.contains { $0.url?.path(percentEncoded: false) == "\(ws)/projects/P2/issues/" }, "archived projects are skipped")
    }

    func testDescriptor() throws {
        struct Secrets: SecretReader { func secret(_ key: String) -> String? { key == "PLANE_TOKEN_acme" ? "tok" : nil } }
        struct NoCommands: CommandRunner {
            func run(_ exe: String, _ args: [String], stdin: Data?, timeout: Duration) async throws -> CommandOutput {
                throw ProviderError.unsupported("cli")
            }
        }
        let env = ProviderEnvironment(http: http, commands: NoCommands(), secrets: Secrets())
        let made = try PlaneTracker.descriptor.make(AccountConfig(account: AccountID(provider: .plane, id: "acme"),
                                                                  values: ["workspace": "acme"]), env)
        XCTAssertEqual((made as? PlaneTracker)?.workspace.host, PlaneWorkspace.cloudHost)
        XCTAssertThrowsError(try PlaneTracker.descriptor.make(AccountConfig(account: AccountID(provider: .plane, id: "x")), env))
    }

    func testDescriptorHasVendorCLI() throws {
        let cli = try XCTUnwrap(PlaneTracker.descriptor.cli)
        XCTAssertEqual(cli.binary, "plane-cli")
        XCTAssertEqual(cli.minVersion, "0.2.2")
        XCTAssertEqual(cli.release, .trebiCatalog(entry: "plane"))
        XCTAssertEqual(cli.tokenEnv, "PLANE_API_KEY")
        XCTAssertEqual(cli.defaultHost, PlaneWorkspace.cloudHost)
        XCTAssertEqual(cli.managedEnv, "PLANE_MANAGED_BY")
        XCTAssertTrue(cli.lockedFlags.contains("--api-key"))
        XCTAssertTrue(cli.deniedCommands.contains(["auth", "login"]))
        XCTAssertTrue(PlaneTracker.descriptor.fields.contains { $0.key == cli.hostField })
    }
}
