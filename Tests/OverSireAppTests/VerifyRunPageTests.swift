import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

@MainActor
final class VerifyRunPageTests: XCTestCase {
    private var savedSource: (any VerifyRunSource)!
    private var savedPause: (@Sendable (TimeInterval) async -> Void)!
    private var savedDefaults: UserDefaults!
    private var pages: [VerifyRunPage] = []

    override func setUp() {
        savedSource = VerifyRunPage.source
        savedPause = VerifyRunPage.pause
        savedDefaults = RunsPage.defaults
        VerifyRunPage.pause = PauseCounter().pause
        RunsPage.defaults = UserDefaults(suiteName: "oversire-tests-\(UUID())")!
    }

    override func tearDown() {
        pages.forEach { $0.viewWillDisappear() }
        pages = []
        VerifyRunPage.source = savedSource
        VerifyRunPage.pause = savedPause
        RunsPage.defaults = savedDefaults
    }

    private func failedRun() throws -> VerifyRun { try verifyFixture(VerifyRun.self, "verify-run", "failed") }

    private let failLog = [
        "=== RUN   TestMergePartialFail", "--- FAIL: TestMergePartialFail (0.02s)", "=== RUN   TestQueueHold",
        "--- FAIL: TestQueueHold (0.01s)", "FAIL",
    ]

    private func done(_ lines: [String]) -> ScriptedVerifySource.Step {
        let data = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        return .log(VerifyLog(run: "vr_1b2c3d4e5f607182", data: data, next: data.utf8.count, done: true))
    }

    /// A page for the run. It has read the log to its end.
    private func shown(_ run: VerifyRun?, steps: [ScriptedVerifySource.Step], inData: Bool = true, router: Router = Router()) async -> VerifyRunPage {
        let source = ScriptedVerifySource(steps, run: run)
        VerifyRunPage.source = source
        let data = TestAppData()
        if inData, let run { data.verify.set(findings: [], runs: [run], available: []) }
        let p = VerifyRunPage(.verifyRun(run?.id ?? "vr_none"), data: data, router: router)
        pages.append(p)
        p.loadViewIfNeeded()
        p.viewDidAppear()
        await p.settled()
        return p
    }

    private func texts(_ v: NSView) -> [String] {
        var out = (v as? NSTextField).map { [$0.stringValue] } ?? []
        if let c = v as? Chiplet { out.append(c.accessibilityLabel() ?? "") }
        return out + v.subviews.flatMap(texts)
    }

    private func all<T: NSView>(_ type: T.Type, in v: NSView) -> [T] { (v as? T).map { [$0] } ?? [] + v.subviews.flatMap { all(type, in: $0) } }

    private func button(_ title: String, _ p: VerifyRunPage) throws -> ActionButton {
        try XCTUnwrap(all(ActionButton.self, in: p.view).first { $0.title == title }, title)
    }

    func testShowsFactsFailedTestsAndDetails() async throws {
        let p = await shown(try failedRun(), steps: [done(failLog)])
        let t = texts(p.view)
        XCTAssertTrue(t.contains("Exit 1"))
        XCTAssertTrue(t.contains("TestMergePartialFail"))
        XCTAssertTrue(t.contains("Failed tests · 2"))
        XCTAssertTrue(t.contains("/Users/dev/cli/wire"))
        XCTAssertTrue(t.contains("On mini"))
        XCTAssertTrue(t.contains("go test ./..."))
        XCTAssertTrue(p.term.text.string.contains("✖ --- FAIL: TestQueueHold"))
    }

    func testBreadcrumbGoesToRunsAndOrg() async throws {
        let router = Router()
        let p = await shown(try failedRun(), steps: [done(failLog)], router: router)
        let trail = try XCTUnwrap(all(TrailView.self, in: p.view).first)
        let t = texts(trail)
        XCTAssertTrue(t.contains("Runs"))
        XCTAssertTrue(t.contains("oversire"))
        let chips = all(Chiplet.self, in: trail)
        let org = try XCTUnwrap(chips.first { $0.accessibilityLabel() == "Runs of oversire" })
        XCTAssertTrue(org.accessibilityPerformPress())
        XCTAssertEqual(RunsPage.defaults.string(forKey: "runsOrg"), "oversire")
        XCTAssertEqual(router.current, .runs(RunsPage.lastFilter))
        router.go(.home)
        let runs = try XCTUnwrap(chips.first { $0.accessibilityLabel() == "Runs" })
        XCTAssertTrue(runs.accessibilityPerformPress())
        XCTAssertEqual(router.current, .runs(RunsPage.lastFilter))
    }

    func testErrorsOnlyShowsOnlyFailureLines() async throws {
        let p = await shown(try failedRun(), steps: [done(failLog)])
        XCTAssertTrue(p.term.text.string.contains("=== RUN"))
        let chip = try XCTUnwrap(all(ToggleChip.self, in: p.view).first { $0.accessibilityLabel() == "Errors only" })
        XCTAssertTrue(chip.accessibilityPerformPress())
        let lines = p.term.text.string.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines.allSatisfy { $0.hasPrefix("✖ ") })
    }

    func testJumpToFailureSelectsTheLine() async throws {
        let p = await shown(try failedRun(), steps: [done(failLog)])
        try button("Jump to first failure", p).performClick(nil)
        let at = (p.term.text.string as NSString).range(of: "✖ --- FAIL: TestMergePartialFail")
        let picked = p.term.text.selectedRange()
        XCTAssertEqual(picked.location, at.location)
        XCTAssertEqual((p.term.text.string as NSString).substring(with: picked), "✖ --- FAIL: TestMergePartialFail (0.02s)")
    }

    func testAFailedTestJumpsToItsFirstLine() async throws {
        let p = await shown(try failedRun(), steps: [done(failLog)])
        let row = try XCTUnwrap(all(Row.self, in: p.view).first { $0.accessibilityLabel() == "Failed test TestQueueHold" })
        XCTAssertTrue(row.accessibilityPerformPress())
        let at = (p.term.text.string as NSString).range(of: "  === RUN   TestQueueHold")
        XCTAssertEqual(p.term.text.selectedRange().location, at.location)
    }

    func testCopyLogAndCopyCommand() async throws {
        let p = await shown(try failedRun(), steps: [done(failLog)])
        try button("Copy log", p).performClick(nil)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), failLog.joined(separator: "\n") + "\n")
        try button("Copy command", p).performClick(nil)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "cd /Users/dev/cli/wire && oversire verify --fresh --full -- go test ./...")
    }

    func testRunFromAnotherPageFetchesIt() async throws {
        let run = try failedRun()
        let p = await shown(run, steps: [done(failLog)], inData: false)
        let source = try XCTUnwrap(VerifyRunPage.source as? ScriptedVerifySource)
        XCTAssertEqual(source.runCalls, 1)
        p.viewDidAppear()
        await p.settled()
        XCTAssertEqual(source.runCalls, 1)
        XCTAssertTrue(texts(p.view).contains("On mini"))
        XCTAssertTrue(p.term.text.string.contains("--- FAIL: TestQueueHold"))
    }

    func testAnUnknownRunShowsANote() async {
        let p = await shown(nil, steps: [])
        XCTAssertTrue(texts(p.view).contains("OverSire does not know this Verify run."))
    }

    func testNoHomeShowsANote() async {
        let source = ScriptedVerifySource([])
        source.runError = ProviderError.transport("The home daemon is not online.")
        VerifyRunPage.source = source
        let p = VerifyRunPage(.verifyRun("vr_1"), data: TestAppData(), router: Router())
        pages.append(p)
        p.loadViewIfNeeded()
        p.viewDidAppear()
        await p.settled()
        XCTAssertTrue(texts(p.view).contains("The home daemon is not online."))
    }

    func testAQueuedRunWaitsForASlot() async throws {
        var run = try failedRun()
        run.state = .queued
        run.startedAt = nil
        run.endedAt = nil
        let p = await shown(run, steps: [done([])])
        XCTAssertTrue(p.term.text.string.contains("Waits for a slot on mini."))
    }

    func testAnEndedRunWithNoLogSaysSo() async throws {
        let p = await shown(try failedRun(), steps: [done([])])
        XCTAssertTrue(p.term.text.string.contains("No output kept for this run."))
    }

    func testAMissingLogShowsTheMachineNote() async throws {
        let p = await shown(try failedRun(), steps: [.fail(ProviderError.notFound)])
        XCTAssertTrue(p.term.text.string.contains("The log is on mini, and it does not answer. Or the daemon no longer keeps it."))
    }

    func testChunksAppendInOrder() async throws {
        var run = try failedRun()
        run.state = .running
        run.endedAt = nil
        let chunk = { (s: String, next: Int, done: Bool) in ScriptedVerifySource.Step.log(VerifyLog(run: run.id, data: s, next: next, done: done)) }
        let p = await shown(run, steps: [chunk("one\n", 4, false), chunk("two\n--- FAIL: TestQueueHold\n", 30, false), chunk("three\n", 36, false), chunk("", 36, true)])
        let lines = p.term.text.string.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines, ["  one", "  two", "✖ --- FAIL: TestQueueHold", "  three"])
    }

    // MARK: Pure texts

    func testQuotesAnUnsafeFolder() throws {
        var run = try failedRun()
        run.dir = "/Users/dev/my project/it's"
        XCTAssertEqual(VerifyAgain.commandLine(run), #"cd '/Users/dev/my project/it'\''s' && oversire verify --fresh --full -- go test ./..."#)
        run.full = false
        run.dir = nil
        XCTAssertEqual(VerifyAgain.commandLine(run), "oversire verify --fresh -- go test ./...")
        run.command = nil
        XCTAssertNil(VerifyAgain.commandLine(run))
    }

    func testFactsTexts() throws {
        let zone = TimeZone(identifier: "UTC")!
        let facts = VerifyRunFacts.facts(try failedRun(), now: Date(), zone: zone)
        XCTAssertEqual(facts.map { "\($0.label) \($0.value)" }, ["Started Dec 3, 10:00:01", "Ran 1m 35s", "Waited 1s", "Exit 1", "On mini", "Head 7c3d55b clean", "go go1.25.1 darwin/arm64"])
        let details = VerifyRunFacts.details(try failedRun(), zone: zone)
        XCTAssertEqual(details.first { $0.label == "Asked by" }?.value, "mini · work:OVERSIRE-633")
        XCTAssertEqual(details.first { $0.label == "Answers" }?.value, "ran 1 · shared 0 · cached 0")
    }

    func testAStalledRunShowsTheHint() async throws {
        let run = try verifyFixture(VerifyRun.self, "verify-run", "stalled")
        let p = await shown(run, steps: [.log(VerifyLog(run: run.id, data: "", next: 0, done: true))])
        let banner = try XCTUnwrap(all(Banner.self, in: p.view).first)
        let t = texts(banner)
        XCTAssertTrue(t.contains { $0.hasPrefix("No output and no CPU since ") && $0.hasSuffix(" on mbp") }, "\(t)")
        XCTAssertTrue(t.contains(run.stall?.hint ?? "-"))
        XCTAssertTrue(texts(p.view).contains("⚠ Stalled"))
        let details = VerifyRunFacts.details(run, zone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(details.first { $0.label == "Stalled" }?.value, "since Dec 3, 10:05:01")
    }

    // MARK: TermView

    func testAppendKeepsMarks() {
        let t = TermView(lines: ["a"])
        t.append(["b", "c"], errors: [1])
        XCTAssertEqual(t.text.string, "  a\n  b\n✖ c\n")
    }

    func testRevealSelectsTheLine() {
        let t = TermView(lines: ["a", "bb"])
        t.append(["c"])
        t.reveal(line: 1)
        XCTAssertEqual(t.text.selectedRange(), NSRange(location: 4, length: 4))
        t.reveal(line: 2)
        XCTAssertEqual(t.text.selectedRange(), NSRange(location: 9, length: 3))
    }
}
