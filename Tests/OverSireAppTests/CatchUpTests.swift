import Foundation
import OverSireCore
import XCTest
@testable import OverSireApp

final class CatchUpTests: XCTestCase {
    // Sun 1 Nov 10:40, local time.
    let now = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 10, minute: 40))!

    func build(folded: Bool = false, since: Date? = nil, closed: Set<String> = [], notPushed: [(machine: String, item: NotPushed)] = []) -> CatchUp {
        let rows = JourneySample.rows(now: now, folded: folded)
        let subs = zip(JourneySample.subs, JourneySample.titles).map { CatchUpBuilder.Sub(key: $0, title: $1, closed: closed.contains($0)) }
        let s = since ?? lastLook(rows)
        return CatchUpBuilder(key: JourneySample.key, subs: subs, rows: rows, since: s, now: now, notPushed: notPushed).build()
    }

    /// The last item.viewed row, as the page finds it.
    func lastLook(_ rows: [Event]) -> Date? {
        let j = ItemJournal(reader: { nil }, lookPath: nil)
        j.seed(JourneySample.key, rows)
        return j.since(JourneySample.key, before: nil, opened: now)
    }

    func testBoardAndNow() {
        let other = NotPushed(root: "/w", repo: "website", base: "main", ahead: 1, items: ["MCPQ-3"])
        let old = NotPushed(root: "/w", repo: "docs", base: "main", ahead: 4)
        let c = build(notPushed: [("", NotPushed(root: "/w", repo: "cli", base: "main", ahead: 2, items: ["oversire-380"])), ("mbp", other), ("mbp", old)])
        XCTAssertEqual(c.board.map(\.mark), [.merged, .merged, .yours, .merged])
        XCTAssertEqual(c.board.map(\.ships), [["v0.14.0"], ["cli v0.9.2"], [], ["v0.14.0"]])
        XCTAssertEqual(c.merged, 3)
        XCTAssertEqual(c.shipped, 3)
        XCTAssertEqual(c.board[2].note, "code review round 2 · not merged")
        XCTAssertEqual(c.now?.key, "OVERSIRE-380")
        XCTAssertEqual(c.now?.mark, .yours)
        XCTAssertEqual(c.now?.action, .reviewCode)
        XCTAssertEqual(c.now?.text, "Your turn: 380: code review round 2 · not merged")
        XCTAssertEqual(c.now?.since, JourneySample.day(3, 16, 40, now))
        XCTAssertEqual(c.pending.map(\.kind), [.review, .notPushed])
        XCTAssertEqual(c.pending.map(\.text), ["Review 380, code review round 2.", "Not pushed: cli main +2"])
        XCTAssertEqual(c.lastWords?.text, "Keep the comments in SQLite. Drop the JSON copy.")
        XCTAssertEqual(c.decided.map(\.text), ["Approved 378", "Approved 381", "Approved 379", "SQLite"])
        XCTAssertEqual(c.decided.last?.reason, "One store for the daemon.")
    }

    func testCountsSinceYourLastLook() {
        let c = build()
        XCTAssertEqual(c.since, JourneySample.since(now: now))
        XCTAssertFalse(c.folded)
        XCTAssertEqual(c.counts, CatchUp.Counts(commits: 3, ciFails: 1, ciFixed: 1, releases: 1, merges: 0, questions: 0))
        XCTAssertEqual(c.counts.merges, 0, "a zero count stays")
        XCTAssertFalse(c.fresh.contains { $0.kind == .itemViewed })
        XCTAssertEqual(c.lines.map(\.mark), ["✕", "◆", "★"])
        XCTAssertEqual(c.lines.first?.text, "380: cli test #2243 failed: TestMergePartialFail")
    }

    func testFoldsWhenNothingIsNew() {
        let c = build(folded: true)
        XCTAssertTrue(c.folded)
        XCTAssertEqual(c.fresh, [])
        XCTAssertEqual(c.now?.mark, .works)
        XCTAssertEqual(c.now?.text, "Agent works on 380 · turn 6")
        XCTAssertEqual(c.board[2].mark, .works)
    }

    func testNoLookShowsNoFreshRows() {
        let rows = JourneySample.rows(now: now).filter { $0.kind != .itemViewed }
        let c = CatchUpBuilder(key: JourneySample.key, rows: rows, since: nil, now: now).build()
        XCTAssertFalse(c.folded)
        XCTAssertEqual(c.fresh, [])
        XCTAssertTrue(c.counts.isZero)
    }

    func testClosedTodoShowsDone() {
        let c = CatchUpBuilder(key: "OVERSIRE-377", subs: [.init(key: "OVERSIRE-385", title: "Docs", closed: true)], rows: [], since: nil, now: now).build()
        XCTAssertEqual(c.board.first?.mark, .merged)
        XCTAssertEqual(c.board.first?.note, "done")
    }

    func testRecapDropsALineWithNoValidId() {
        let rows = JourneySample.rows(now: now)
        let ok = rows.first { $0.kind == .ciCompleted }!.id
        let reply = """
        {"lines":[{"text":"CI failed, then passed.","ids":["\(ok)"]},{"text":"Made up.","ids":["nope"]},{"text":"No ids."}],
         "decided":[{"text":"SQLite","reason":"One store.","ids":["nope","\(ok)"]}],
         "choices":[{"text":"Bad","ids":[]}]}
        """
        let r = Recap.parse(reply, rows: rows, hash: "h")
        XCTAssertEqual(r?.lines.map(\.text), ["CI failed, then passed."])
        XCTAssertEqual(r?.decided.map(\.ids), [[ok]])
        XCTAssertEqual(r?.decided.first?.reason, "One store.")
        XCTAssertEqual(r?.choices, [])
        XCTAssertNil(Recap.parse("not json", rows: rows, hash: "h"))
    }

    func testRecapInputHidesPrivateText() {
        let d = EventDraft(id: "hook:p1", at: now, kind: .promptSubmitted, item: "OVERSIRE-380", actorType: .human, actor: "ada",
                           via: "hook", summary: "my secret prompt", isPrivate: true)
        let text = Recap.input(key: "OVERSIRE-377", title: "", since: nil, rows: [Event(seq: 1, seenAt: now, draft: d)]).text
        XCTAssertFalse(text.contains("secret"))
        XCTAssertTrue(text.contains("(private)"))
    }

    func testRecapClipCutsAtSentenceOrWord() {
        let sentence = "This is a sentence that ends here. Then more words follow to make it long."
        XCTAssertEqual(Recap.clip(sentence, 45), "This is a sentence that ends here.")
        let words = String(repeating: "word ", count: 30)
        let clipped = Recap.clip(words, 30)
        XCTAssertTrue(clipped.hasSuffix("…"))
        XCTAssertLessThanOrEqual(clipped.count, 30)
        XCTAssertTrue(words.hasPrefix(String(clipped.dropLast())))
        XCTAssertEqual(Recap.clip("Short.", 140), "Short.")
    }

    func testRecapCacheNeedsTheSameRows() {
        let job = RecapJob(path: nil, ai: { nil })
        let rows = JourneySample.rows(now: now)
        var r = JourneySample.recap(rows: rows)
        r.hash = Recap.hash(rows)
        job.put("oversire-377", r)
        XCTAssertEqual(job.recap("OVERSIRE-377", rows: rows)?.lines.count, 3)
        XCTAssertNil(job.recap("OVERSIRE-377", rows: Array(rows.dropLast())), "new rows make the recap old")
        job.confirm("OVERSIRE-377", r.choices[0])
        XCTAssertEqual(job.recap("OVERSIRE-377", rows: rows)?.choices, [])
    }

    func testDayTimeFormats() {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 12))!
        let recent = cal.date(from: DateComponents(year: 2026, month: 11, day: 5, hour: 15, minute: 5))!
        let older = cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 15, minute: 5))!
        XCTAssertEqual(dayTime(recent, now: now), "Thu 15:05")
        XCTAssertEqual(dayTime(older, now: now.addingTimeInterval(5 * 86400)), "Sun 1 Nov, 15:05")
        XCTAssertEqual(CatchUpBuilder.day(recent, now: now), "Thu")
        XCTAssertEqual(CatchUpBuilder.day(older, now: now.addingTimeInterval(5 * 86400)), "Sun 1 Nov")
    }
}
