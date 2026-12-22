import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// What the ticket panel does with an artifact (OVERSIRE-702).
@MainActor
final class ArtifactActionsTests: XCTestCase {
    private let http = ArtifactFakeHTTP()
    private var opened: [URL] = []
    private var copied: [String] = []
    private var notes: [String] = []
    private var questions: [(title: String, info: String)] = []
    private var answer = true
    private let btd = AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    private var actions: ArtifactActions {
        var a = ArtifactActions(client: { [http] machine in DaemonClient(base: URL(string: "http://\(machine):7690")!, token: nil, http: http) },
                                open: { [self] u in opened.append(u) }, copy: { [self] s in copied.append(s) },
                                confirm: { [self] title, info in questions.append((title, info)); return answer },
                                tell: { [self] s in notes.append(s) })
        a.accounts = { [btd] in [btd] }
        a.thisMachine = "mba"
        return a
    }

    private func row(_ target: String = "claude:btd", state: ArtifactCopyState = .published,
                     url: String? = "https://claude.ai/public/artifacts/9f2c", local: String = "http://127.0.0.1:7690/artifacts/0123",
                     machine: String = "mbp", name: String = "ui-preview") -> ArtifactRow {
        ArtifactRow(id: "acme-142.\(name)", name: name, tickets: ["ACME-142"], machine: machine, kind: "html", tier: "A", latest: 3, target: target,
                    copy: ArtifactCopy(target: target, state: state, version: 3, url: url, at: at),
                    local: local,
                    path: "/Users/fritz/.local/share/oversire/artifacts/store/acme-142.\(name)/3", comments: 0, updatedAt: at)
    }

    func testThisMacCopyOpensAndCopiesTheStableLink() {
        let a = actions
        let r = row("mac", url: "http://127.0.0.1:7690/h/eyJ.x/")
        a.open(r)
        XCTAssertEqual(opened.map(\.absoluteString), ["http://127.0.0.1:7690/artifacts/0123"])
        a.copyLink(r)
        XCTAssertEqual(copied, ["http://127.0.0.1:7690/artifacts/0123"])
    }

    func testThisMacCopyWithNoLocalUsesTheCopyURL() {
        let a = actions
        let r = row("mac", url: "http://127.0.0.1:7690/h/eyJ.x/", local: "")
        a.open(r)
        XCTAssertEqual(opened.map(\.absoluteString), ["http://127.0.0.1:7690/h/eyJ.x/"])
        a.copyLink(r)
        XCTAssertEqual(copied, ["http://127.0.0.1:7690/h/eyJ.x/"])
    }

    func testViewCallsInjected() {
        var seen: [String] = []
        var a = actions
        a.thisMachine = "mbp"
        a.view = { seen.append($0.name) }
        let r = row("mac")
        let m = ArtifactRowModel(r, thisMachine: "mbp", targets: ArtifactsPopupModel(current: "mac", accounts: [btd]))
        XCTAssertEqual(m.buttons.first, ArtifactRowModel.Button.view)
        let view = ArtifactRowView(m, actions: a)
        guard let button = view.descendant({ ($0 as? NSButton)?.title == "Open in OverSire" }) as? ActionButton else {
            return XCTFail("no Open in OverSire button")
        }
        button.onClick?()
        XCTAssertEqual(seen, ["ui-preview"])
    }

    func testOpenOpenLocalAndCopyLink() {
        let a = actions
        a.open(row())
        XCTAssertEqual(opened.map(\.absoluteString), ["https://claude.ai/public/artifacts/9f2c"])
        a.openLocal(row())
        XCTAssertEqual(opened.last?.absoluteString, "http://127.0.0.1:7690/artifacts/0123")
        a.copyLink(row())
        XCTAssertEqual(copied, ["https://claude.ai/public/artifacts/9f2c"])
        a.copyLink(row(url: nil))
        XCTAssertEqual(copied.last, "http://127.0.0.1:7690/artifacts/0123", "the This Mac link stands in")
        a.open(row(url: nil))
        XCTAssertEqual(notes, ["ui-preview has no link yet."])
    }

    func testShareOpensThePageAndYesMarksTheShareOnTheRowMachine() async {
        let a = actions
        http.shared["mbp"] = row()
        await a.share(row())
        XCTAssertEqual(opened.map(\.absoluteString), ["https://claude.ai/public/artifacts/9f2c"], "the page opens first")
        XCTAssertEqual(questions.map(\.title), ["Did you share ui-preview with the org in claude.ai?"])
        let calls = http.artifactCalls("/shared")
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.method, "POST")
        XCTAssertEqual(calls.first?.url, "http://mbp:7690/v1/artifacts/acme-142.ui-preview/shared")
        XCTAssertTrue(notes.isEmpty)
    }

    func testShareWithNoCallsNothing() async {
        answer = false
        await actions.share(row())
        XCTAssertEqual(opened.count, 1, "the page opens first")
        XCTAssertTrue(http.artifactCalls("/shared").isEmpty)
    }

    func testCopyTailnetLinkCopiesURL() async {
        let a = actions
        http.shares["mbp"] = ArtifactShare(id: "s-1", artifact: "acme-142.ui-preview", scope: .tailnet,
                                           url: "http://mbp.tail8ed2.ts.net:7690/share/s-1", version: 3,
                                           by: "codex", createdAt: at)
        await a.copyTailnetLink(row())
        XCTAssertEqual(copied, ["http://mbp.tail8ed2.ts.net:7690/share/s-1"])
        XCTAssertEqual(notes, ["Copied a tailnet link of ui-preview. It opens on each device of your Tailscale network."])
        let call = http.calls.first { $0.method == "POST" && $0.url.hasSuffix("/shares") }
        XCTAssertEqual(call?.url, "http://mbp:7690/v1/artifacts/acme-142.ui-preview/shares")
        XCTAssertEqual(try? JSONDecoder().decode(ArtifactShareNew.self, from: call?.body ?? Data()),
                       ArtifactShareNew(scope: .tailnet, reuse: true))
    }

    func testCopyTailnetLinkShowsReason() async {
        http.shareStatus["mbp"] = 503
        http.shareError["mbp"] = "Tailscale is off on this Mac"
        await actions.copyTailnetLink(row())
        XCTAssertEqual(notes, ["Tailscale is off on this Mac"])
        XCTAssertTrue(copied.isEmpty)
    }

    func testCopyTailnetLinkNotFound() async {
        await actions.copyTailnetLink(row())
        XCTAssertEqual(notes, ["Could not make a link on mbp. Update the daemon if it is older than this app."])
        XCTAssertTrue(copied.isEmpty)
    }

    func testMoveAsksThenMovesTheArtifactOnTheRowMachine() async {
        await actions.move(row(), to: "mac")
        XCTAssertEqual(questions.map(\.title), ["Move ui-preview to This Mac?"])
        XCTAssertTrue(questions[0].info.contains("Claude · BTD"), questions[0].info)
        let moves = http.moves()
        XCTAssertEqual(moves, [ArtifactMove(to: "mac", id: "acme-142.ui-preview")])
        XCTAssertEqual(http.calls.first { $0.url.contains("/move") }?.url, "http://mbp:7690/v1/artifacts/move")
    }

    func testMoveWithNoCallsNothingAndAKeptArtifactTellsItsReason() async {
        answer = false
        await actions.move(row(), to: "mac")
        XCTAssertTrue(http.moves().isEmpty)
        answer = true
        http.moveResult["mbp"] = ArtifactMoveResult(moved: [], kept: [ArtifactAnswer(artifact: row(), version: 3,
                                                                                     next: ArtifactNext(next: "refused", reason: "This Mac cannot serve a page that uses claude.use."))])
        await actions.move(row(), to: "mac")
        XCTAssertEqual(notes, ["Kept on Claude · BTD: This Mac cannot serve a page that uses claude.use."])
    }

    func testPublishAgainTellsTheNextStep() async {
        let a = actions
        http.published["mbp"] = ArtifactAnswer(artifact: row(), version: 3, next: ArtifactNext(next: "waiting", reason: "No Claude session runs this put."))
        await a.publishAgain(row())
        XCTAssertEqual(notes, ["Waiting for Claude · BTD · v3 · No Claude session runs this put."])
        XCTAssertEqual(http.artifactCalls("/publish").map(\.url), ["http://mbp:7690/v1/artifacts/acme-142.ui-preview/publish"])
        http.published["mbp"] = ArtifactAnswer(artifact: row(), version: 3, next: ArtifactNext(next: "refused", reason: "BTD is not logged in."))
        await a.publishAgain(row())
        XCTAssertEqual(notes.last, "Not published · BTD is not logged in.")
        http.published["mbp"] = ArtifactAnswer(artifact: row(), version: 4, next: ArtifactNext(next: "done"))
        await a.publishAgain(row())
        XCTAssertEqual(notes.last, "Published · v4")
    }

    func testShowVersionsOpensTheLocalLinkOfTheClickedVersion() async {
        http.detail["mbp"] = ArtifactDetail(artifact: row(), versions: [
            ArtifactVersion(n: 3, at: at.addingTimeInterval(-7200), by: "claude s1", files: 12, bytes: 1000, tier: "A", local: "http://127.0.0.1:7690/artifacts/v3"),
            ArtifactVersion(n: 2, at: at.addingTimeInterval(-86400 * 3), by: "codex", files: 4, bytes: 500, tier: "A", local: "http://127.0.0.1:7690/artifacts/v2"),
        ], copies: [])
        let lines = await actions.showVersions(row(), from: NSView(), now: at)
        XCTAssertEqual(lines.map(\.text), ["v3 · 2 h ago · claude s1 · 12 files", "v2 · 3 d ago · codex · 4 files"])
        XCTAssertTrue(opened.isEmpty)
        lines[1].open()
        XCTAssertEqual(opened.map(\.absoluteString), ["http://127.0.0.1:7690/artifacts/v2"])
        XCTAssertEqual(http.artifactCalls("/acme-142.ui-preview").count, 1)
    }

    /// OVERSIRE-1116: a version with a label shows it after the number. A version with no label keeps its line.
    func testShowVersionsShowsLabel() async {
        http.detail["mbp"] = ArtifactDetail(artifact: row(), versions: [
            ArtifactVersion(n: 5, at: at.addingTimeInterval(-7200), by: "you", files: 4, bytes: 1000, tier: "A",
                            local: "http://127.0.0.1:7690/artifacts/v5", label: "snapshot"),
            ArtifactVersion(n: 4, at: at.addingTimeInterval(-86400 * 3), by: "codex", files: 4, bytes: 500, tier: "A",
                            local: "http://127.0.0.1:7690/artifacts/v4"),
        ], copies: [])
        let lines = await actions.showVersions(row(), from: NSView(), now: at)
        XCTAssertEqual(lines.map(\.text), ["v5 · snapshot · 2 h ago · you · 4 files", "v4 · 3 d ago · codex · 4 files"])
    }

    func testAnErrorTellsItsText() async {
        await actions.publishAgain(row())
        XCTAssertEqual(notes, ["Not found"])
        await actions.showVersions(row(), from: NSView(), now: at)
        XCTAssertEqual(notes, ["Not found", "Not found"])
    }

    func testCopyPathIsThePathOfTheModel() {
        let other = row(machine: "mini")
        let m = ArtifactRowModel(other, thisMachine: "mba", targets: ArtifactsPopupModel(current: other.target, accounts: [btd]))
        actions.copyPath(other)
        XCTAssertEqual(copied, [m.copyPath])
        XCTAssertEqual(copied, ["mini:/Users/fritz/.local/share/oversire/artifacts/store/acme-142.ui-preview/3"])
        actions.copyPath(row(machine: "mba"))
        XCTAssertEqual(copied.last, "/Users/fritz/.local/share/oversire/artifacts/store/acme-142.ui-preview/3")
    }

    // MARK: The link of a session (OVERSIRE-1124)

    /// The picker lists the running sessions with a check on the linked one. A pick posts the session to the daemon of the row.
    func testLinkSessionPostsTheChoice() async throws {
        let linked = ArtifactSession(id: "tab-1:leaf-1", harness: "claude", title: "Add the daemon schema to the contract.",
                                     folder: "/Users/dev/code/oversire/.wt/oversire-241", lastTurn: at)
        let other = ArtifactSession(id: "cli:ses_5d4c3b2a1e9f", harness: "opencode", title: "Fix the export of a canvas",
                                    folder: "/Users/dev/code/oversire/.wt/oversire-260", lastTurn: at.addingTimeInterval(-180))
        http.session["mbp"] = ArtifactSessionPage(artifact: "acme-142.ui-preview", link: ArtifactSessionLink(state: .live, session: linked),
                                                  sessions: [linked, other])
        let menu = await actions.linkSession(row(), from: NSView(), now: at)
        XCTAssertEqual(menu?.items.map(\.title), ["claude · “Add the daemon schema to the contract.” · oversire-241 · 1 min ago",
                                                  "opencode · “Fix the export of a canvas” · oversire-260 · 3 min ago", "Unlink"])
        XCTAssertEqual(menu?.items.map(\.state), [.on, .off, .off], "the linked session has a check")
        XCTAssertEqual(http.artifactCalls("/session").map(\.url), ["http://mbp:7690/v1/artifacts/acme-142.ui-preview/session"])
        let pick = try XCTUnwrap(menu?.items[1])
        _ = pick.target?.perform(pick.action!, with: pick)
        _ = await Wait.until { http.artifactCalls("/session").contains { $0.method == "POST" } }
        let post = try XCTUnwrap(http.artifactCalls("/session").last)
        XCTAssertEqual(post.method, "POST")
        XCTAssertEqual(post.url, "http://mbp:7690/v1/artifacts/acme-142.ui-preview/session")
        XCTAssertEqual(try JSONDecoder().decode(ArtifactSessionSet.self, from: post.body), ArtifactSessionSet(session: "cli:ses_5d4c3b2a1e9f"))
        XCTAssertTrue(notes.isEmpty)
    }

    /// Unlink posts a clear. A broken link keeps its Unlink item when no session runs.
    func testUnlinkPostsClear() async throws {
        http.session["mbp"] = ArtifactSessionPage(artifact: "acme-142.ui-preview", link: ArtifactSessionLink(state: .broken, reason: "The session ended."))
        let menu = await actions.linkSession(row(), from: NSView(), now: at)
        XCTAssertEqual(menu?.items.map(\.title), ["No running sessions on mbp", "Unlink"])
        XCTAssertEqual(menu?.items.map(\.isEnabled), [false, true])
        let unlink = try XCTUnwrap(menu?.items.last)
        _ = unlink.target?.perform(unlink.action!, with: unlink)
        _ = await Wait.until { http.artifactCalls("/session").contains { $0.method == "POST" } }
        let post = try XCTUnwrap(http.artifactCalls("/session").last)
        XCTAssertEqual(try JSONDecoder().decode(ArtifactSessionSet.self, from: post.body), ArtifactSessionSet(clear: true))
        XCTAssertTrue(notes.isEmpty)
    }

    /// An artifact with no link and no running session shows one disabled line, and no Unlink.
    func testNoRunningSessions() async {
        http.session["mbp"] = ArtifactSessionPage(artifact: "acme-142.ui-preview", link: ArtifactSessionLink(state: .none))
        let menu = await actions.linkSession(row(), from: NSView(), now: at)
        XCTAssertEqual(menu?.items.map(\.title), ["No running sessions on mbp"])
        XCTAssertEqual(menu?.items.map(\.isEnabled), [false])
    }

    /// A 409 of the daemon tells its message.
    func testLinkSessionConflictTells() async throws {
        http.session["mbp"] = ArtifactSessionPage(artifact: "acme-142.ui-preview", link: ArtifactSessionLink(state: .none),
                                                  sessions: [ArtifactSession(id: "s-4f8a2c1e", harness: "claude", title: "Fix the status light")])
        http.sessionStatus["mbp"] = 409
        http.sessionError["mbp"] = "The session s-4f8a2c1e ended. Link a running session."
        let menu = await actions.linkSession(row(), from: NSView(), now: at)
        let pick = try XCTUnwrap(menu?.items.first)
        _ = pick.target?.perform(pick.action!, with: pick)
        _ = await Wait.until { !notes.isEmpty }
        XCTAssertEqual(notes, ["The session s-4f8a2c1e ended. Link a running session."])
    }
}
