import OverSireCore
import XCTest
@testable import OverSireApp

final class DescriptionSaverTests: XCTestCase {
    private func block(_ n: Int) -> String { "\(OverSireBlock.start)\n\n- Run \(n)\n\n\(OverSireBlock.end)" }
    private func body(_ text: String, _ n: Int) -> String { "\(text)\n\n\(block(n))" }

    private final class Spy {
        var writes: [String] = []
        var reads = 0
    }

    private func saver(_ spy: Spy, read: Result<CurrentBody, ProviderError>?, writeFails: String? = nil) -> DescriptionSaver {
        DescriptionSaver(read: { done in
            spy.reads += 1
            done(read ?? .failure(.transport("offline")))
        }, write: { b, done in
            spy.writes.append(b)
            done(writeFails)
        })
    }

    private func run(_ s: DescriptionSaver, _ d: DescriptionDrafts.Draft, force: Bool = false, current: CurrentBody? = nil) -> SaveOutcome {
        var out: SaveOutcome?
        s.save(d, force: force, current: current) { out = $0 }
        return out ?? .failed("no answer")
    }

    private func draft(_ text: String, base: String) -> DescriptionDrafts.Draft { .init(text: text, baseBody: base, startedAt: Date()) }

    func testWriteKeepsTheFreshBlock() {
        let spy = Spy()
        let s = saver(spy, read: .success(CurrentBody(body: body("Old", 2))))
        XCTAssertEqual(run(s, draft("New", base: body("Old", 1))), .saved)
        XCTAssertEqual(spy.writes, [body("New", 2)])
    }

    func testConflictWritesNothing() {
        let spy = Spy()
        let s = saver(spy, read: .success(CurrentBody(body: "Theirs\nsame", by: "ada")))
        guard case .conflict(let c) = run(s, draft("Mine\nsame", base: "Old\nsame")) else { return XCTFail("no conflict") }
        XCTAssertEqual(c.theirs, "Theirs\nsame")
        XCTAssertEqual(c.current.by, "ada")
        XCTAssertEqual(c.diff, [EditDiffLine(kind: .removed, text: "Mine"), EditDiffLine(kind: .added, text: "Theirs")])
        XCTAssertTrue(spy.writes.isEmpty)
    }

    func testTheirsEqualToMineWritesNothing() {
        let spy = Spy()
        let s = saver(spy, read: .success(CurrentBody(body: body("Same", 2))))
        XCTAssertEqual(run(s, draft("Same", base: "Old")), .saved)
        XCTAssertTrue(spy.writes.isEmpty)
    }

    func testReadFailureIsUnchecked() {
        let spy = Spy()
        XCTAssertEqual(run(saver(spy, read: nil), draft("New", base: "Old")), .unchecked("offline"))
        XCTAssertTrue(spy.writes.isEmpty)
    }

    func testForceSkipsTheRead() {
        let spy = Spy()
        let cur = CurrentBody(body: body("Theirs", 3))
        XCTAssertEqual(run(saver(spy, read: nil), draft("Mine", base: body("Old", 1)), force: true, current: cur), .saved)
        XCTAssertEqual(spy.reads, 0)
        XCTAssertEqual(spy.writes, [body("Mine", 3)])
    }

    func testForceWithoutCurrentUsesTheBaseBlock() {
        let spy = Spy()
        _ = run(saver(spy, read: nil), draft("Mine", base: body("Old", 1)), force: true)
        XCTAssertEqual(spy.writes, [body("Mine", 1)])
    }

    func testWriteFailure() {
        let spy = Spy()
        let s = saver(spy, read: .success(CurrentBody(body: "Old")), writeFails: "Plane said no")
        XCTAssertEqual(run(s, draft("New", base: "Old")), .failed("Plane said no"))
    }

    func testOnlyTheBlockChangedIsNoConflict() {
        let spy = Spy()
        let s = saver(spy, read: .success(CurrentBody(body: body("Old", 9))))
        XCTAssertEqual(run(s, draft("New", base: body("Old", 1))), .saved)
        XCTAssertEqual(spy.writes, [body("New", 9)])
    }

    func testTrailingSpaceInTheTrackerIsNoConflict() {
        let spy = Spy()
        let s = saver(spy, read: .success(CurrentBody(body: "Old\n")))
        XCTAssertEqual(run(s, draft("New", base: "Old")), .saved)
        XCTAssertEqual(spy.writes, ["New"])
    }
}
