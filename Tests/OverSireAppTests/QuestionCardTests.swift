import OverSireCore
import XCTest
@testable import OverSireApp

final class QuestionCardTests: XCTestCase {
    private let session = SessionRef(workspace: WorkspaceRef(account: AccountID(provider: "orca", id: "local"), id: "w1"), id: "t1")
    private let single = QuestionItem(id: "q1", text: "Which store?", kind: .single, options: [.init(label: "SQLite"), .init(label: "JSON")],
                                      allowsOther: true)
    private let multi = QuestionItem(id: "q2", text: "Which tests?", kind: .multi, options: [.init(label: "Unit"), .init(label: "uishots"), .init(label: "Live")])

    @MainActor
    private func card(_ items: [QuestionItem], via: SessionQuestion.Via = .form, sent: ((QuestionAnswer) -> Void)? = nil) -> QuestionCard {
        let q = SessionQuestion(id: "orca:local:m1", session: session, origin: .session, items: items, via: via, askedAt: Date())
        var a = QuestionCard.Actions()
        if let sent { a.send = sent }
        a.reveal = {}
        return QuestionCard(QuestionBoard.Entry(question: q, state: .open, firstSeen: Date()), place: QuestionPlace(runtime: "Orca", host: "this Mac"),
                            checkedAt: nil, actions: a)
    }

    @MainActor
    func testSendIsOffUntilEachItemIsValid() {
        var got: [QuestionAnswer] = []
        let c = card([single, multi]) { got.append($0) }
        XCTAssertEqual(c.sendButton?.isEnabled, false)
        c.pick(0, of: "q1")
        XCTAssertEqual(c.sendButton?.isEnabled, false)
        c.send()
        XCTAssertTrue(got.isEmpty)
        c.pick(2, of: "q2")
        XCTAssertEqual(c.sendButton?.isEnabled, true)
        c.send()
        XCTAssertEqual(got.first?.items.map(\.choices), [["SQLite"], ["Live"]])
    }

    @MainActor
    func testMultiKeepsMoreThanOneChoice() {
        let c = card([multi])
        c.pick(0, of: "q2")
        c.pick(1, of: "q2")
        XCTAssertEqual(c.draft.choices["q2"], ["Unit", "uishots"])
        c.pick(0, of: "q2")
        XCTAssertEqual(c.draft.choices["q2"], ["uishots"])
    }

    @MainActor
    func testSingleKeepsOneChoiceAndOtherTextReplacesIt() {
        let c = card([single])
        c.pick(0, of: "q1")
        c.pick(1, of: "q1")
        XCTAssertEqual(c.draft.choices["q1"], ["JSON"])
        c.write("Postgres", in: "q1")
        XCTAssertEqual(c.draft.choices["q1"], [])
        XCTAssertTrue(c.canSend)
        XCTAssertEqual(c.draft.answer(c.question).items.first?.other, "Postgres")
    }

    @MainActor
    func testWaitingHasNoSend() {
        var got: [QuestionAnswer] = []
        let c = card([single], via: .waiting) { got.append($0) }
        XCTAssertNil(c.sendButton)
        c.pick(0, of: "q1")
        c.send()
        XCTAssertTrue(got.isEmpty)
        XCTAssertFalse(c.canSend)
    }

    @MainActor
    func testApproveSendsOnPick() {
        var got: [QuestionAnswer] = []
        let c = card([.approve(id: "p", text: "npm test")], via: .permission) { got.append($0) }
        c.pick(1, of: "p")
        XCTAssertEqual(got.first?.items.first?.choices, [QuestionItem.deny])
    }

    @MainActor
    func testDraftStaysWhenTheBoardRedraws() {
        let c = card([single])
        c.pick(0, of: "q1")
        var e = c.entry
        e.stale = true
        c.update(e, checkedAt: Date())
        XCTAssertEqual(c.draft.choices["q1"], ["SQLite"])
        XCTAssertTrue(c.canSend)
    }

    @MainActor
    func testAnswerToAnOfflineRunnerSaysSent() {
        let q = SessionQuestion(id: "runner:s1:m1", session: session, origin: .session, items: [single], via: .runnerInput, askedAt: Date())
        let answered = QuestionBoard.Entry(question: q, state: .answeredHere(QuestionAnswer(question: q.id, items: []), at: Date()), firstSeen: Date())
        func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
        let place = QuestionPlace(runtime: "OverSire runner", host: "mba", local: false)
        var offline = place
        offline.offline = true
        XCTAssertTrue(texts(QuestionCard(answered, place: offline, checkedAt: nil, actions: .init())).contains("Sent, the runner is offline"))
        XCTAssertTrue(texts(QuestionCard(answered, place: place, checkedAt: nil, actions: .init())).contains("Session works"))
    }

    @MainActor
    func testIntakeCardNamesEnhanceOrGroom() {
        func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
        let project = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "TREBI")
        func card(_ id: String) -> QuestionCard {
            let q = SessionQuestion(id: "daemon:mba:m1", session: session, origin: .intake(ItemRef(project: project, id: id, key: "TREBI", url: URL(string: "https://app.plane.so")!)),
                                    items: [single], via: .form, askedAt: Date())
            return QuestionCard(QuestionBoard.Entry(question: q, state: .open, firstSeen: Date()), place: QuestionPlace(runtime: "OverSire daemon", host: "mba"),
                                checkedAt: nil, actions: .init())
        }
        XCTAssertTrue(texts(card("i-1")).contains("Enhance asks"))
        XCTAssertTrue(texts(card(StartKey.groom("TREBI"))).contains("Groom asks"))
    }

    func testSpan() {
        XCTAssertEqual(QuestionCard.span(20), "now")
        XCTAssertEqual(QuestionCard.span(4 * 60), "4 min")
        XCTAssertEqual(QuestionCard.span(65 * 60), "1 h 5 min")
        XCTAssertEqual(QuestionCard.span(120 * 60), "2 h")
    }

    // MARK: Keep going

    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)

    @MainActor
    private func keepCard(_ plan: KeepGoingPlan?, now: Date? = nil, hold: (() -> Void)? = nil) -> QuestionCard {
        let q = SessionQuestion(id: "daemon:mba:turn:1", session: session, origin: .session, items: [.init(id: "q", text: "Shall I go on?", kind: .free)],
                                via: .turn, askedAt: t0, keepGoing: plan)
        var a = QuestionCard.Actions()
        a.hold = hold
        let at = now ?? t0
        return QuestionCard(QuestionBoard.Entry(question: q, state: .open, firstSeen: t0), place: QuestionPlace(runtime: "OverSire daemon", host: "mba"),
                            checkedAt: nil, now: { at }, actions: a)
    }

    func testKeepGoingCountdownText() {
        let p = KeepGoingPlan(state: .planned, answerAt: t0.addingTimeInterval(102), reply: "Yes, continue.")
        XCTAssertEqual(QuestionCard.keepGoingText(p, now: t0), "Keep going answers \"Yes, continue.\" in 1:42")
        XCTAssertEqual(QuestionCard.keepGoingText(p, now: t0.addingTimeInterval(97)), "Keep going answers \"Yes, continue.\" in 0:05")
        XCTAssertEqual(QuestionCard.keepGoingText(p, now: t0.addingTimeInterval(500)), "Keep going answers \"Yes, continue.\" in 0:00")
    }

    func testHeldText() {
        for p in [KeepGoingPlan(state: .held, reason: .held), KeepGoingPlan(state: .skipped, reason: .choice)] {
            XCTAssertEqual(QuestionCard.keepGoingText(p, now: t0), "Keep going does not answer this question. It waits for you.")
        }
    }

    func testStoppedText() {
        XCTAssertEqual(QuestionCard.keepGoingText(KeepGoingPlan(state: .stopped, inRow: 3, limit: 3), now: t0),
                       "Keep going answered 3 times in a row. It stops here and waits for you.")
    }

    @MainActor
    func testWaitForMeCallsHold() throws {
        var held = 0
        let plan = KeepGoingPlan(state: .planned, answerAt: t0.addingTimeInterval(120), reply: "Yes, continue.")
        let c = keepCard(plan) { held += 1 }
        let button = try XCTUnwrap(c.descendant { ($0 as? NSButton)?.title == "Wait for me" } as? NSButton)
        button.performClick(nil)
        XCTAssertEqual(held, 1)
        XCTAssertFalse(button.isEnabled)
    }

    @MainActor
    func testNoHoldButtonWithoutAPlanOrAction() {
        let plan = KeepGoingPlan(state: .planned, answerAt: t0.addingTimeInterval(120))
        XCTAssertNil(keepCard(plan).descendant { ($0 as? NSButton)?.title == "Wait for me" })
        XCTAssertNil(keepCard(nil, hold: {}).descendant { ($0 as? NSButton)?.title == "Wait for me" })
        XCTAssertNil(keepCard(KeepGoingPlan(state: .held), hold: {}).descendant { ($0 as? NSButton)?.title == "Wait for me" })
    }
}
