import XCTest
@testable import OverSireCore

/// The Arbor links of a review (OVERSIRE-1063). The fixtures arbor-links/ are shared with cli/arbor.
final class ArborLinksTests: XCTestCase {
    private let base = ArborBase(machine: "mbp", url: URL(string: "http://127.0.0.1:7691")!)

    private func summary(_ key: String = "OVERSIRE-1", group: String? = ".wt/oversire-1", root: String = "/srv/ws",
                         repos: [ReviewRepo]? = nil, parts: [ReviewPart]? = nil, mode: ReviewMode? = nil, prs: [ReviewPR]? = nil,
                         state: ReviewState = .ready, kind: ReviewKind = .code, landed: [LandedRepo]? = nil) -> ReviewSummary {
        let repos = repos ?? [ReviewRepo(name: "app", branch: key.lowercased(), base: "main", ahead: 1,
                                         path: "\(root)/\(group ?? "")/app")]
        let now = Date(timeIntervalSince1970: 1_796_896_800)
        return ReviewSummary(key: key, kind: kind, machine: "mbp", state: state, root: root, group: group, repos: repos,
                             updatedAt: now, parts: parts, mode: mode, prs: prs, mergedAt: landed == nil ? nil : now, landed: landed)
    }

    private func part(_ key: String, root: String = "/srv/ws", group: String? = nil) -> ReviewPart {
        ReviewPart(key: key, root: root, group: group ?? ".wt/\(key.lowercased())", state: .ready)
    }

    private func file(_ path: String = "cmd/run.go", repo: String = "app", status: FileStatus = .modified, binary: Bool = false,
                      item: String? = nil) -> ReviewFile {
        ReviewFile(repo: repo, path: path, status: status, added: 1, removed: 0, binary: binary, item: item)
    }

    // MARK: Base and refusal

    func testPickLocalUsesLoopback() {
        let info = ArborInfo(state: .running, version: "0.3.0", loopback: "http://127.0.0.1:7691", tailnet: "http://mbp.tail1234.ts.net:7691")
        let b = ArborBase.pick(info, machine: "mbp", local: true)
        XCTAssertEqual(b, ArborBase(machine: "mbp", url: URL(string: "http://127.0.0.1:7691")!))
        XCTAssertNil(ArborBase.refusal(info, machine: "mbp", local: true))
        let starting = ArborInfo(state: .starting, loopback: "http://127.0.0.1:7691")
        XCTAssertNotNil(ArborBase.pick(starting, machine: "mbp", local: true))
    }

    func testPickRemoteUsesTailnet() {
        let info = ArborInfo(state: .running, version: "0.3.0", loopback: "http://127.0.0.1:7691", tailnet: "http://mbp.tail1234.ts.net:7691")
        let b = ArborBase.pick(info, machine: "mbp", local: false)
        XCTAssertEqual(b, ArborBase(machine: "mbp", url: URL(string: "http://mbp.tail1234.ts.net:7691")!))
        XCTAssertNil(ArborBase.refusal(info, machine: "mbp", local: false))
    }

    func testPickRemoteWithNoTailnetIsNil() {
        let info = ArborInfo(state: .running, version: "0.3.0", loopback: "http://127.0.0.1:7691")
        XCTAssertNil(ArborBase.pick(info, machine: "mbp", local: false))
        XCTAssertEqual(ArborBase.refusal(info, machine: "mbp", local: false), "Arbor on mbp does not serve the tailnet.")
    }

    func testPickStoppedIsNil() {
        for state in [ArborStateName.off, .failed, .old, .unsupported] {
            let info = ArborInfo(state: state, loopback: "http://127.0.0.1:7691", tailnet: "http://mbp.tail1234.ts.net:7691")
            XCTAssertNil(ArborBase.pick(info, machine: "mbp", local: true), state.rawValue)
            XCTAssertNil(ArborBase.pick(info, machine: "mbp", local: false), state.rawValue)
        }
    }

    func testRefusalTexts() {
        XCTAssertEqual(ArborBase.refusal(nil, machine: "mbp", local: true), "Update oversire on mbp to use Arbor.")
        XCTAssertEqual(ArborBase.refusal(ArborInfo(state: .off), machine: "mbp", local: true), "Arbor is off on mbp.")
        XCTAssertEqual(ArborBase.refusal(ArborInfo(state: .failed), machine: "mbp", local: true), "Arbor does not run on mbp.")
        XCTAssertEqual(ArborBase.refusal(ArborInfo(state: .unsupported), machine: "mbp", local: true), "Arbor is not supported on mbp.")
        XCTAssertEqual(ArborBase.refusal(ArborInfo(state: .old), machine: "mbp", local: true),
                       "Arbor on mbp is too old. Run arbor server restart there.")
    }

    // MARK: Changes

    func testChangesPlainReview() {
        let links = ArborLinks.changes(summary(), base: base)
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.title, "ws on mbp")
        XCTAssertEqual(links.first?.url.absoluteString, "http://127.0.0.1:7691/srv/ws/-/changes?base=checkout&part=.wt%2Foversire-1")
    }

    func testChangesFoldedParentHasAllParts() {
        let s = summary(parts: [part("OVERSIRE-2"), part("OVERSIRE-3"), part("OVERSIRE-1")])
        let links = ArborLinks.changes(s, base: base)
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.url.absoluteString,
                       "http://127.0.0.1:7691/srv/ws/-/changes?base=checkout&part=.wt%2Foversire-2&part=.wt%2Foversire-3&part=.wt%2Foversire-1")
    }

    func testChangesOnePart() {
        let s = summary(parts: [part("OVERSIRE-2"), part("OVERSIRE-3"), part("OVERSIRE-1")])
        let links = ArborLinks.changes(s, base: base, part: "OVERSIRE-2")
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.url.absoluteString, "http://127.0.0.1:7691/srv/ws/-/changes?base=checkout&part=.wt%2Foversire-2")
        XCTAssertTrue(ArborLinks.changes(s, base: base, part: "NOPE-1").isEmpty)
    }

    func testChangesTwoRootsGiveTwoLinks() {
        let s = summary(root: "/srv/ws-a", parts: [part("OVERSIRE-2", root: "/srv/ws-a"), part("OVERSIRE-1", root: "/srv/ws-b")])
        let links = ArborLinks.changes(s, base: base)
        XCTAssertEqual(links.map(\.title), ["ws-a on mbp", "ws-b on mbp"])
        XCTAssertEqual(links.map(\.url.absoluteString), [
            "http://127.0.0.1:7691/srv/ws-a/-/changes?base=checkout&part=.wt%2Foversire-2",
            "http://127.0.0.1:7691/srv/ws-b/-/changes?base=checkout&part=.wt%2Foversire-1",
        ])
    }

    func testChangesGroupOutsideRoot() {
        let s = summary(group: "/srv/other/app-5", repos: [ReviewRepo(name: "app", branch: "app-5", base: "main", ahead: 1, path: "/srv/other/app-5")])
        let links = ArborLinks.changes(s, base: base)
        XCTAssertEqual(links.map(\.url.absoluteString), ["http://127.0.0.1:7691/srv/other/app-5/-/changes?base=checkout"])
        XCTAssertEqual(links.first?.title, "app-5 on mbp")
    }

    func testChangesPRModeBase() {
        let pr = ReviewPR(repo: "ada/app", folder: "app", number: 3, url: "https://x/3", branch: "app-6", base: "main", headSha: "a1b2c3d")
        let s = summary("APP-6", group: ".wt/app-6", mode: .pr, prs: [pr])
        XCTAssertEqual(ArborLinks.changes(s, base: base).first?.url.absoluteString,
                       "http://127.0.0.1:7691/srv/ws/-/changes?base=origin%2Fmain&part=.wt%2Fapp-6")
        let other = ReviewPR(repo: "ada/cli", folder: "cli", number: 4, url: "https://x/4", branch: "app-6", base: "dev", headSha: "a1b2c3d")
        var mixed = s
        mixed.repos = [ReviewRepo(name: "app", branch: "app-6", base: "main", ahead: 1), ReviewRepo(name: "cli", branch: "app-6", base: "main", ahead: 1)]
        mixed.prs = [pr, other]
        XCTAssertEqual(ArborLinks.changes(mixed, base: base).first?.url.absoluteString,
                       "http://127.0.0.1:7691/srv/ws/-/changes?base=checkout&part=.wt%2Fapp-6")
        var none = s
        none.prs = nil
        XCTAssertEqual(ArborLinks.changes(none, base: base).first?.url.absoluteString,
                       "http://127.0.0.1:7691/srv/ws/-/changes?base=checkout&part=.wt%2Fapp-6")
    }

    func testChangesMergedOrPlanIsEmpty() {
        XCTAssertTrue(ArborLinks.changes(summary(state: .merged), base: base).isEmpty)
        XCTAssertTrue(ArborLinks.changes(summary(group: nil, repos: [], kind: .plan), base: base).isEmpty)
    }

    // MARK: Files and merges

    func testFileAtLineNewSide() {
        let url = ArborLinks.file(file(), in: summary(), base: base, line: 41)
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:7691/srv/ws/.wt/oversire-1/app/-/diff/cmd/run.go?base=checkout#L41")
    }

    func testFileOldSide() {
        let url = ArborLinks.file(file(), in: summary(), base: base, line: 12, side: .old)
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:7691/srv/ws/.wt/oversire-1/app/-/diff/cmd/run.go?base=checkout#O12")
    }

    func testFileDeletedUsesOldSide() {
        let url = ArborLinks.file(file("old/removed.go", status: .deleted), in: summary(), base: base, line: 12, side: .new)
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:7691/srv/ws/.wt/oversire-1/app/-/diff/old/removed.go?base=checkout#O12")
    }

    func testFileNoLineHasNoFragment() {
        let plain = ArborLinks.file(file(), in: summary(), base: base)
        XCTAssertEqual(plain?.absoluteString, "http://127.0.0.1:7691/srv/ws/.wt/oversire-1/app/-/diff/cmd/run.go?base=checkout")
        let binary = ArborLinks.file(file(binary: true), in: summary(), base: base, line: 41)
        XCTAssertEqual(binary?.absoluteString, "http://127.0.0.1:7691/srv/ws/.wt/oversire-1/app/-/diff/cmd/run.go?base=checkout")
    }

    func testFileInFoldedReviewUsesThePartOfTheFile() {
        let repos = [ReviewRepo(name: "app", branch: "a", base: "main", ahead: 1, item: "OVERSIRE-2"),
                     ReviewRepo(name: "app", branch: "b", base: "main", ahead: 1, item: "OVERSIRE-1",
                                path: "/srv/other/oversire-1/app")]
        let s = summary(repos: repos, parts: [part("OVERSIRE-2"), part("OVERSIRE-1")])
        let url = ArborLinks.file(file(item: "OVERSIRE-2"), in: s, base: base)
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:7691/srv/ws/.wt/oversire-2/app/-/diff/cmd/run.go?base=checkout")
        let other = ArborLinks.file(file(item: "OVERSIRE-1"), in: s, base: base)
        XCTAssertEqual(other?.absoluteString, "http://127.0.0.1:7691/srv/other/oversire-1/app/-/diff/cmd/run.go?base=checkout")
    }

    func testFileSingleGroupUsesRepoPath() {
        let repo = ReviewRepo(name: "app", branch: "app-1", base: "main", ahead: 1, path: "/srv/ws/.wt/app-1")
        let s = summary(group: ".wt/app-1", repos: [repo])
        let url = ArborLinks.file(file("cmd/main.go"), in: s, base: base)
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:7691/srv/ws/.wt/app-1/-/diff/cmd/main.go?base=checkout")
    }

    func testFileMergedUsesCompare() {
        let landed = LandedRepo(name: "app", path: "/srv/app", base: "main", from: "a1b2c3d", to: "c4d5e6f", commits: 2, source: .merge)
        var s = summary(state: .merged, landed: [landed])
        s.repos = []
        let url = ArborLinks.file(file("docs/readme.md"), in: s, base: base)
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:7691/srv/app/-/compare/a1b2c3d...c4d5e6f/docs/readme.md")
        var noFrom = landed
        noFrom.from = nil
        XCTAssertNil(ArborLinks.landed(noFrom, base: base))
        XCTAssertNil(ArborLinks.file(file("docs/readme.md"), in: summary(state: .merged, landed: [noFrom]), base: base))
        XCTAssertEqual(ArborLinks.landed(landed, base: base)?.absoluteString, "http://127.0.0.1:7691/srv/app/-/compare/a1b2c3d...c4d5e6f")
    }

    // MARK: Epic

    func testEpicGroupsByMachineAndFolder() {
        let a = summary("A-1", group: ".wt/a-1", repos: [ReviewRepo(name: "app", branch: "a", base: "main", ahead: 1, path: "/srv/ws/.wt/a-1/app")])
        var b = summary("B-1", group: ".wt/b-1", repos: [ReviewRepo(name: "app", branch: "b", base: "main", ahead: 1, path: "/srv/ws/.wt/b-1/app")])
        b.machine = "mba"
        let bases = ["mbp": base, "mba": ArborBase(machine: "mba", url: URL(string: "http://mba.tail1234.ts.net:7691")!)]
        var c = summary("C-1")
        c.machine = "nobase"
        let links = ArborLinks.epic([.init(summary: a), .init(summary: b), .init(summary: c)], bases: bases)
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links.map(\.title), ["ws on mbp", "ws on mba"])
        XCTAssertEqual(links[0].url.absoluteString, "http://127.0.0.1:7691/srv/ws/-/changes?base=checkout&part=.wt%2Fa-1")
        XCTAssertEqual(links[1].url.absoluteString, "http://mba.tail1234.ts.net:7691/srv/ws/-/changes?base=checkout&part=.wt%2Fb-1")
        let same = ArborLinks.epic([.init(summary: a), .init(summary: summary("A-2", parts: [part("A-2")]))], bases: bases)
        XCTAssertEqual(same.count, 1)
        XCTAssertEqual(same.first?.url.absoluteString, "http://127.0.0.1:7691/srv/ws/-/changes?base=checkout&part=.wt%2Fa-1&part=.wt%2Fa-2")
    }

    func testAddressEncodesSegments() {
        let encoded = ArborLinks.address(base.url, folder: "/srv/my #100%? ws/-/x", view: "diff/a#b%c?.go",
                                         query: [URLQueryItem(name: "base", value: "checkout"), URLQueryItem(name: "part", value: ".wt/a b")],
                                         fragment: "#L3")?.absoluteString
        XCTAssertEqual(encoded, "http://127.0.0.1:7691/srv/my%20%23100%25%3F%20ws/%2D/x/-/diff/a%23b%25c%3F.go?base=checkout&part=.wt%2Fa+b#L3")
    }

    // MARK: Shared cases

    func testSharedCases() throws {
        struct WantedLink: Decodable { let title: String; let url: String }
        struct Want: Decodable {
            let changes: [WantedLink]?
            let file: String?
            let landed: [String]?
        }
        struct Case: Decodable {
            let base: String
            let summary: ReviewSummary
            let file: ReviewFile?
            let line: Int?
            let side: String?
            let part: String?
            let want: Want
        }
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contract/fixtures/arbor-links")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertGreaterThanOrEqual(names.count, 11)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        for name in names {
            let c = try dec.decode(Case.self, from: Data(contentsOf: dir.appendingPathComponent(name)))
            let b = ArborBase(machine: "mbp", url: try XCTUnwrap(URL(string: c.base)))
            if let want = c.want.changes {
                let got = ArborLinks.changes(c.summary, base: b, part: c.part)
                XCTAssertEqual(got.count, want.count, name)
                for (i, w) in want.enumerated() where i < got.count {
                    XCTAssertEqual(got[i].title, w.title, name)
                    XCTAssertEqual(got[i].url.absoluteString, w.url, name)
                }
            }
            if let want = c.want.file {
                let f = try XCTUnwrap(c.file, name)
                let url = ArborLinks.file(f, in: c.summary, base: b, line: c.line, side: c.side == "old" ? .old : .new)
                XCTAssertEqual(url?.absoluteString, want, name)
            }
            if let want = c.want.landed {
                let landed = c.summary.landed ?? []
                XCTAssertEqual(landed.count, want.count, name)
                for (i, l) in landed.enumerated() where i < want.count {
                    let got = ArborLinks.landed(l, base: b)?.absoluteString
                    if want[i].isEmpty {
                        XCTAssertNil(got, name)
                    } else {
                        XCTAssertEqual(got, want[i], name)
                    }
                }
            }
        }
    }
}
