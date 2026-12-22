import OverSireCore
import XCTest
@testable import OverSireApp

/// One model for each row of the design page, and the other states (OVERSIRE-702).
final class ArtifactRowModelTests: XCTestCase {
    private let btd = AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func model(_ name: String, kind: String, machine: String = "mbp", target: String = "claude:btd", state: ArtifactCopyState = .published,
                       version: Int = 1, url: String? = "https://claude.ai/public/artifacts/9f2c", isStatic: Bool? = nil, isPrivate: Bool? = nil,
                       isUnchecked: Bool? = nil, reason: String? = nil, comments: Int = 0, thisMachine: String = "mba",
                       accounts: [AgentAccountDef]? = nil, session: ArtifactSessionLink? = nil) -> ArtifactRowModel {
        let copy = ArtifactCopy(target: target, state: state, version: version, url: url, isStatic: isStatic, isPrivate: isPrivate,
                                isUnchecked: isUnchecked, reason: reason, at: at)
        let path = "/Users/fritz/.local/share/oversire/artifacts/store/acme-142.\(name)/\(version)"
        let row = ArtifactRow(id: "acme-142.\(name)", name: name, tickets: ["ACME-142"], machine: machine, kind: kind, tier: "A", latest: version, target: target, copy: copy,
                              local: "http://127.0.0.1:7690/artifacts/0123456789abcdef0123456789abcdef", path: path, comments: comments, updatedAt: at,
                              session: session)
        return ArtifactRowModel(row, thisMachine: thisMachine, targets: ArtifactsPopupModel(current: target, accounts: accounts ?? [btd]))
    }

    // MARK: The design rows

    func testPublishedPageOnClaude() {
        let m = model("ui-preview", kind: "html", version: 3, comments: 2)
        XCTAssertEqual(m.kindGlyph, "</>")
        XCTAssertEqual(m.kindWord, "HTML")
        XCTAssertEqual(m.chip.glyph, "C")
        XCTAssertEqual(m.chip.word, "Claude · BTD")
        XCTAssertEqual(m.chip.hex, 0xE69F00)
        XCTAssertEqual(m.state.symbol, "checkmark.circle.fill")
        XCTAssertEqual(m.state.text, "Published · v3 · shared with the org · 2 comments")
        XCTAssertEqual(m.buttons, [.open, .copyLink])
        XCTAssertEqual(m.accessibilityLabel, "ui-preview, HTML, Claude · BTD, Published · v3 · shared with the org · 2 comments")
    }

    func testStaticCopyOnClaude() {
        let m = model("plan", kind: "doc", version: 2, isStatic: true)
        XCTAssertEqual(m.kindGlyph, "¶")
        XCTAssertEqual(m.kindWord, "Doc")
        XCTAssertEqual(m.chip.glyph, "C")
        XCTAssertEqual(m.chip.word, "Claude · BTD")
        XCTAssertEqual(m.state.symbol, "doc.text")
        XCTAssertEqual(m.state.text, "Static copy · v2 · the charts do not update on Claude")
        XCTAssertEqual(m.buttons, [.open])
    }

    func testWaitingCopyOnClaude() {
        let m = model("flow", kind: "canvas", state: .waiting, version: 1, url: nil, reason: "a Codex session saved it")
        XCTAssertEqual(m.kindGlyph, "▦")
        XCTAssertEqual(m.kindWord, "Canvas")
        XCTAssertEqual(m.chip.glyph, "C")
        XCTAssertEqual(m.chip.word, "Claude · BTD")
        XCTAssertEqual(m.state.symbol, "clock")
        XCTAssertEqual(m.state.text, "Waiting for Claude · BTD · v1 · a Codex session saved it")
        XCTAssertEqual(m.buttons, [.openLocal])
    }

    func testPrivateCopyOnClaude() {
        let m = model("export-dialog", kind: "html", version: 1, isPrivate: true)
        XCTAssertEqual(m.kindGlyph, "</>")
        XCTAssertEqual(m.state.symbol, "lock.fill")
        XCTAssertEqual(m.state.text, "Private · share in claude.ai · v1")
        XCTAssertEqual(m.buttons, [.share])
    }

    func testPublishedDocOnThisMac() {
        let m = model("notes", kind: "doc", target: "mac", version: 5)
        XCTAssertEqual(m.kindGlyph, "¶")
        XCTAssertEqual(m.chip.glyph, "M")
        XCTAssertEqual(m.chip.word, "This Mac")
        XCTAssertEqual(m.chip.hex, 0x56B4E9)
        XCTAssertEqual(m.state.text, "Published · v5", "no shared with the org on This Mac")
        XCTAssertEqual(m.buttons, [.open])
    }

    // MARK: The other states

    func testRefusedAndFailed() {
        let refused = model("flow", kind: "react", target: "mac", state: .refused, url: nil,
                            reason: "This Mac cannot serve a page that uses claude.use.")
        XCTAssertEqual(refused.state.symbol, "nosign")
        XCTAssertEqual(refused.state.text, "Not published · This Mac cannot serve a page that uses claude.use.")
        XCTAssertEqual(refused.buttons, [.openLocal])
        XCTAssertEqual(refused.kindGlyph, "</>")
        XCTAssertEqual(refused.kindWord, "React")
        let failed = model("x", kind: "html", state: .failed, url: nil, reason: "Claude did not answer.")
        XCTAssertEqual(failed.state.symbol, "xmark.circle.fill")
        XCTAssertEqual(failed.state.text, "Failed · Claude did not answer.")
        XCTAssertEqual(failed.buttons, [.openLocal])
    }

    func testUncheckedCopyAndOneComment() {
        let m = model("x", kind: "report", isUnchecked: true, comments: 1)
        XCTAssertEqual(m.state.text, "Published · v1 · shared with the org · account not checked · 1 comment")
        XCTAssertEqual(m.kindGlyph, "▤")
        XCTAssertEqual(m.kindWord, "Report")
    }

    func testAPathOfAnotherMachineShowsTheMachine() {
        let other = model("x", kind: "html", machine: "mini", thisMachine: "mba")
        XCTAssertEqual(other.copyPath, "mini:/Users/fritz/.local/share/oversire/artifacts/store/acme-142.x/1")
        let here = model("x", kind: "html", machine: "mba", thisMachine: "mba")
        XCTAssertEqual(here.copyPath, "/Users/fritz/.local/share/oversire/artifacts/store/acme-142.x/1")
    }

    func testAMissingAccountAndTheMenu() {
        let missing = model("x", kind: "html", target: "claude:old")
        XCTAssertEqual(missing.chip.glyph, "C")
        XCTAssertEqual(missing.chip.word, "Claude · Old (no account)")
        XCTAssertEqual(missing.state.text, "Published · v1 · shared with the org")
        XCTAssertEqual(missing.menu, [.moveTo([.init(target: "mac", title: "This Mac"), .init(target: "claude:btd", title: "Claude · BTD")]),
                                      .publishAgain, .showVersions, .copyTailnetLink, .copyPath])
        XCTAssertEqual(model("x", kind: "html").menu.first, .moveTo([.init(target: "mac", title: "This Mac")]),
                       "Move to lists each target but the current one")
    }

    func testMenuHasTailnetLink() {
        XCTAssertTrue(model("x", kind: "html").menu.contains(.copyTailnetLink))
        let row = ArtifactRow(id: "login-flow-7k2q", name: "login-flow", tickets: [], machine: "mbp", latest: 0, target: "mac",
                              local: "http://127.0.0.1:7690/artifacts/t", comments: 0, updatedAt: at)
        XCTAssertFalse(ArtifactRowModel(row, thisMachine: "mbp", targets: ArtifactsPopupModel(current: "mac", accounts: [btd]))
            .menu.contains(.copyTailnetLink), "a row with no version has nothing to share")
    }

    func testDesignSystemKind() {
        let (glyph, word) = ArtifactRowModel.kind("design-system")
        XCTAssertEqual(glyph, "◐")
        XCTAssertEqual(word, "Design system")
    }

    func testViewButton() {
        let withLink = model("x", kind: "html", machine: "mbp", target: "mac", thisMachine: "mbp")
        XCTAssertEqual(withLink.buttons.first, .view)
        XCTAssertEqual(ArtifactRowModel.Button.view.title, "Open in OverSire")
        XCTAssertEqual(ArtifactRowModel.Button.view.label("x"), "Open x in OverSire")
        // A loopback link of another machine cannot load here, so the row has no view.
        let other = model("x", kind: "html", machine: "mini", target: "mac", thisMachine: "mba")
        XCTAssertFalse(other.buttons.contains(.view))
        // A row with no link has no view.
        let noLink = ArtifactRow(id: "x-7k2q", name: "x", tickets: [], machine: "mbp", latest: 0, target: "mac",
                                 local: "", comments: 0, updatedAt: at)
        XCTAssertFalse(ArtifactRowModel(noLink, thisMachine: "mbp", targets: ArtifactsPopupModel(current: "mac", accounts: [btd])).buttons.contains(.view))
    }

    func testNoVersionYet() {
        let row = ArtifactRow(id: "login-flow-7k2q", name: "login-flow", tickets: [], machine: "mbp", latest: 0, target: "mac",
                              local: "http://127.0.0.1:7690/artifacts/t", comments: 0, updatedAt: at)
        let m = ArtifactRowModel(row, thisMachine: "mbp", targets: ArtifactsPopupModel(current: "mac", accounts: [btd]))
        XCTAssertEqual(m.state.text, "No version yet")
        XCTAssertEqual(m.state.symbol, "circle.dashed")
        XCTAssertEqual(m.buttons, [.view], "a loopback link of this machine opens in the viewer")
        XCTAssertEqual(m.menu, [.moveTo([.init(target: "claude:btd", title: "Claude · BTD")]), .publishAgain, .showVersions])
        XCTAssertEqual(m.kindGlyph, "")
        XCTAssertEqual(m.copyPath, "")
    }

    // MARK: The link of a session (OVERSIRE-1124)

    /// Each state of the link has its own symbol and its own words, with a session and without one.
    func testLinkChipForEachState() {
        let s = ArtifactSession(id: "tab-1:leaf-1", harness: "claude", title: "plan OVERSIRE-1012", folder: "/Users/dev/code/oversire")
        let cases: [(ArtifactSessionLink, String, String)] = [
            (ArtifactSessionLink(state: .live, session: s), "circle.fill", "Linked · claude · “plan OVERSIRE-1012” · live"),
            (ArtifactSessionLink(state: .queued, session: s), "circle.lefthalf.filled", "Linked · claude · “plan OVERSIRE-1012” · queued"),
            (ArtifactSessionLink(state: .broken, session: s, reason: "The session ended."), "xmark.circle", "Link broken · claude · “plan OVERSIRE-1012”"),
            (ArtifactSessionLink(state: .none, session: s), "circle", "Not linked"),
            (ArtifactSessionLink(state: .live), "circle.fill", "Linked · live"),
            (ArtifactSessionLink(state: .queued), "circle.lefthalf.filled", "Linked · queued"),
            (ArtifactSessionLink(state: .broken), "xmark.circle", "Link broken"),
        ]
        for (link, symbol, text) in cases {
            let chip = ArtifactRowModel.link(link)
            XCTAssertEqual(chip.symbol, symbol, text)
            XCTAssertEqual(chip.text, text)
        }
        let four = cases.prefix(4).map { ArtifactRowModel.link($0.0) }
        XCTAssertEqual(Set(four.map(\.symbol)).count, 4, "each state has its own symbol")
        XCTAssertEqual(Set(four + four).count, 4, "the states differ, and equal chips hash the same")
    }

    func testMenuHasLinkSession() {
        XCTAssertTrue(model("x", kind: "html", session: ArtifactSessionLink(state: .none)).menu.contains(.linkSession))
        XCTAssertFalse(model("x", kind: "html").menu.contains(.linkSession), "a row of a daemon before the link has no picker")
    }

    func testAccessibilityLabelHasTheLink() {
        let m = model("x", kind: "html", session: ArtifactSessionLink(state: .live, session: ArtifactSession(id: "s", harness: "claude", title: "plan X")))
        XCTAssertEqual(m.accessibilityLabel, "x, HTML, Claude · BTD, Published · v1 · shared with the org, Linked · claude · “plan X” · live")
        XCTAssertNil(model("x", kind: "html").link)
    }
}

/// Color is never the only signal: each state has a symbol and a text, each chip a glyph and a word (OVERSIRE-702).
final class ArtifactRowModelNeverColorOnlyTests: XCTestCase {
    private let btd = AgentAccountDef(id: "claude:btd", harness: "claude", provider: .anthropic, login: .oauth)

    private func model(_ target: String, _ copy: ArtifactCopy) -> ArtifactRowModel {
        let row = ArtifactRow(id: "acme-142.a", name: "a", tickets: ["ACME-142"], machine: "mbp", kind: "html", tier: "A", latest: 1, target: target, copy: copy,
                              local: "http://127.0.0.1:7690/artifacts/a", path: "/tmp/a", comments: 0, updatedAt: Date())
        return ArtifactRowModel(row, thisMachine: "mbp", targets: ArtifactsPopupModel(current: target, accounts: [btd]))
    }

    func testEachStateHasASymbolAndAText() {
        let at = Date()
        let copies: [(String, ArtifactCopy)] = [
            ("claude:btd", ArtifactCopy(target: "claude:btd", state: .published, version: 1, url: "u", at: at)),
            ("claude:btd", ArtifactCopy(target: "claude:btd", state: .published, version: 1, url: "u", isStatic: true, at: at)),
            ("claude:btd", ArtifactCopy(target: "claude:btd", state: .published, version: 1, url: "u", isPrivate: true, at: at)),
            ("claude:btd", ArtifactCopy(target: "claude:btd", state: .waiting, version: 1, at: at)),
            ("claude:btd", ArtifactCopy(target: "claude:btd", state: .refused, version: 1, at: at)),
            ("claude:btd", ArtifactCopy(target: "claude:btd", state: .failed, version: 1, at: at)),
            ("mac", ArtifactCopy(target: "mac", state: .published, version: 1, url: "u", isUnchecked: true, at: at)),
        ]
        var symbols: Set<String> = []
        for (t, c) in copies {
            let m = model(t, c)
            XCTAssertFalse(m.state.symbol.isEmpty, m.state.text)
            XCTAssertFalse(m.state.text.isEmpty)
            XCTAssertFalse(m.chip.glyph.isEmpty)
            XCTAssertFalse(m.chip.word.isEmpty)
            symbols.insert(m.state.symbol)
        }
        XCTAssertEqual(symbols.count, 6, "published, static, private, waiting, refused and failed each have their own symbol")
    }

    func testEachChipHasAGlyphAndAWord() {
        for (t, glyph, word) in [("mac", "M", "This Mac"), ("claude:btd", "C", "Claude · Btd")] {
            let m = model(t, ArtifactCopy(target: t, state: .published, version: 1, at: Date()))
            XCTAssertEqual(m.chip.glyph, glyph)
            XCTAssertEqual(m.chip.word, word)
        }
    }
}
