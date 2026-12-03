import XCTest
import OverSireCore
@testable import OverSireAI

final class TestMapPromptsTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    func testCutsTheOutlineAtTheBudget() {
        let paths = (0..<3000).map { "Sources/Module\($0 / 100)/File\($0).swift" }
        let o = TestMapOutline(repo: "a/b", paths: paths, dirs: [TestDirCount(dir: "Sources", files: 3000)], manifests: ["Package.swift"])
        let text = TestMapPrompts.input(outline: o, current: nil, graphs: [], suspects: [], mode: .draft).text
        XCTAssertLessThanOrEqual(text.count, TestMapPrompts.outlineBudget + 60)
        XCTAssertTrue(text.hasPrefix("Sources/Module0/File0.swift\n"))
        XCTAssertTrue(text.contains("more paths are not shown."))
        XCTAssertTrue(text.hasSuffix("Sources: 3000"))
    }

    func testAShortOutlineIsThePaths() {
        let o = TestMapOutline(repo: "a/b", paths: ["Makefile", "api/main.py"], dirs: [], manifests: [])
        XCTAssertEqual(TestMapPrompts.input(outline: o, current: nil, graphs: [], suspects: [], mode: .draft).text, "Makefile\napi/main.py")
    }

    func testInputHoldsTheMapTheGraphsAndTheSuspects() {
        let o = TestMapOutline(repo: "a/b", paths: ["x"], dirs: [], manifests: [], ciCommands: ["make test"])
        let map = TestMap(repo: "a/b", revision: 2, state: .active,
                          suites: [TestMapSuite(id: "ai:.", kind: .ai, root: ".", command: ["make", "test"],
                                                units: [TestMapUnit(name: "api", globs: ["api/**"])])], updatedAt: at)
        let g = TestGraph(repo: "a/b", suite: "swiftpm:.", kind: .swiftpm, version: 1, manifest: "m",
                          units: [TestGraphUnit(name: "CoreTests", reads: [TestRead(path: "Sources/Core", deep: true), TestRead(path: "Package.swift")])],
                          builtAt: at)
        let i = TestMapPrompts.input(outline: o, current: map, graphs: [g], suspects: [TestSuspect(suite: "ai:.", unit: "api", run: "vr_1", at: at)], mode: .check)
        XCTAssertEqual(i.context["mode"], "check")
        XCTAssertEqual(i.context["ciCommands"], "make test")
        XCTAssertEqual(i.context["current"], #"[{"command":["make","test"],"kind":"ai","root":".","units":[{"globs":["api/**"],"name":"api"}]}]"#)
        XCTAssertEqual(i.context["graphs"], "Suite swiftpm:. (swiftpm):\n- CoreTests: Sources/Core/**, Package.swift")
        XCTAssertEqual(i.context["suspects"], "- ai:. api failed in run vr_1 on 2027-01-15")
    }

    func testParsesAGoodReply() throws {
        let reply = """
        ```json
        {"suites":[{"kind":"ai","root":".","command":["make","test"],"units":[{"name":"api","globs":["api/**"],"args":["TEST=api"]},{"name":"web","globs":["web/"],"args":[]}],
        "rules":[{"glob":"docs/**","target":"none","units":[],"note":"Docs need no test."},{"glob":"shared/*.py","target":"units","units":["api"]},{"glob":"Makefile","target":"all"}]}],
        "notes":["Docs run no test."]}
        ```
        """
        let p = try TestMapPrompts.parse(reply, base: 3, mode: .draft, engine: "api-key", at: at)
        XCTAssertEqual(p.base, 3)
        XCTAssertEqual(p.engine, "api-key")
        XCTAssertEqual(p.notes, ["Docs run no test."])
        let s = try XCTUnwrap(p.suites.first)
        XCTAssertEqual(s.id, "ai:.")
        XCTAssertEqual(s.units?.map(\.name), ["api", "web"])
        XCTAssertNil(s.units?[1].args)
        XCTAssertEqual(s.rules, [TestMapRule(glob: "docs/**", target: .none, source: .ai, note: "Docs need no test."),
                                 TestMapRule(glob: "shared/*.py", target: .units, units: ["api"], source: .ai),
                                 TestMapRule(glob: "Makefile", target: .all, source: .ai)])
    }

    func testAGraphSuiteKeepsUnitNamesThatTheReplyDoesNotList() throws {
        let reply = #"{"suites":[{"kind":"swiftpm","root":".","rules":[{"glob":"Sources/Shared/**","target":"units","units":["CoreTests"]}]}]}"#
        let p = try TestMapPrompts.parse(reply, base: 1, mode: .check, engine: "api-key", at: at)
        XCTAssertEqual(p.suites.first?.id, "swiftpm:.")
    }

    func testABadGlobThrows() {
        for glob in ["/etc/**", "a/../b", "src/{a,b}/*", "a**/b", ""] {
            let reply = #"{"suites":[{"kind":"ai","root":".","rules":[{"glob":"\#(glob)","target":"all"}]}]}"#
            XCTAssertThrowsError(try TestMapPrompts.parse(reply, base: 1, mode: .draft, engine: "x", at: at), glob) {
                guard case .badReply? = $0 as? AIError else { return XCTFail("\($0)") }
            }
        }
    }

    func testAnUnknownTargetThrows() {
        let unknownTarget = #"{"suites":[{"kind":"ai","rules":[{"glob":"a/**","target":"some"}]}]}"#
        let unknownUnit = #"{"suites":[{"kind":"ai","units":[{"name":"api","globs":["api/**"]}],"rules":[{"glob":"a/**","target":"units","units":["web"]}]}]}"#
        for reply in [unknownTarget, unknownUnit, "no json", #"{"notes":[]}"#] {
            XCTAssertThrowsError(try TestMapPrompts.parse(reply, base: 1, mode: .draft, engine: "x", at: at), reply) {
                guard case .badReply? = $0 as? AIError else { return XCTFail("\($0)") }
            }
        }
    }
}
