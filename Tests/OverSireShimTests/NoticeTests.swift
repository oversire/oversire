@preconcurrency import UserNotifications
import XCTest

@testable import OverSireShim

@MainActor
final class FakeCenter: NoticePosting {
    var shown: [UNNotificationRequest] = []
    var categories: [String: UNNotificationCategory] = [:]
    /// The calls in order.
    var calls: [String] = []

    func deliver(_ request: UNNotificationRequest) {
        calls.append("deliver \(request.identifier)")
        shown.removeAll { $0.identifier == request.identifier }
        shown.append(request)
    }

    func removeDelivered(_ ids: [String]) { shown.removeAll { ids.contains($0.identifier) } }
    func delivered() async -> [UNNotificationRequest] { shown }

    func setCategories(_ new: Set<UNNotificationCategory>) async {
        calls.append("categories")
        categories = Dictionary(uniqueKeysWithValues: new.map { ($0.identifier, $0) })
    }

    func actions(_ id: String) -> [String] {
        let content = shown.first { $0.identifier == id }?.content
        return categories[content?.categoryIdentifier ?? ""]?.actions.map(\.title) ?? []
    }
}

@MainActor
final class NoticeTests: XCTestCase {
    private var state = HomeState.live(Home(machine: "mbp", api: HomeLink.local, token: nil, pages: HomeLink.local))
    private let center = FakeCenter()
    private var opened: [String] = []
    private var posted: [(path: String, button: String?, text: String?)] = []
    private var refuses: Error?

    private func notices() -> Notices {
        Notices(center: center, settled: { [unowned self] in state }, press: { [unowned self] call, field, text in
            if let refuses { throw refuses }
            posted.append((call.path, call.body?["button"], field.map { "\($0)=\(text ?? "")" }))
        }, open: { [unowned self] in opened.append($0) }, act: { _, _ in })
    }

    private func question() throws -> ShimNotice { try fixture(ShimNotice.self, "notice/question.json") }
    private func failed() throws -> ShimNotice { try fixture(ShimNotice.self, "notice/ci-failed.json") }

    func testContent() async throws {
        let notices = notices()
        notices.post(try question())
        notices.post(try failed())
        await notices.done()
        let cases: [(String, String, UNNotificationInterruptionLevel, Bool, [String])] = [
            ("need:OVERSIRE-1", "? Question · OVERSIRE-1", .timeSensitive, true, ["Reply", "Deny"]),
            ("end-123", "✕ CI failed · cli", .active, false, ["Open logs", "Re-run failed"]),
        ]
        for (id, title, level, sound, actions) in cases {
            let content = try XCTUnwrap(center.shown.first { $0.identifier == id }?.content, id)
            XCTAssertEqual(content.title, title)
            XCTAssertEqual(content.interruptionLevel, level, id)
            XCTAssertEqual(content.sound != nil, sound, id)
            XCTAssertEqual(center.actions(id), actions)
        }
        let reply = try XCTUnwrap(center.categories.values.flatMap(\.actions).first { $0.title == "Reply" })
        XCTAssertEqual((reply as? UNTextInputNotificationAction)?.textInputPlaceholder, "Write an answer")
        XCTAssertTrue(center.categories.values.flatMap(\.actions).first { $0.title == "Deny" }?.options.contains(.destructive) == true)
        // The categories are in before the notice.
        XCTAssertLessThan(try XCTUnwrap(center.calls.lastIndex(of: "categories")), try XCTUnwrap(center.calls.lastIndex(of: "deliver end-123")))
    }

    /// The same id replaces the notice, and a later start keeps the buttons of the delivered ones.
    func testCategoriesAtStart() async throws {
        let first = notices()
        first.post(try question())
        await first.done()
        center.categories = [:]
        await notices().done()
        XCTAssertEqual(center.actions("need:OVERSIRE-1"), ["Reply", "Deny"])
    }

    func testFiveButtons() async throws {
        var notice = try failed()
        let button = try XCTUnwrap(notice.buttons.last)
        notice.buttons = [NoticeButton(id: "logs", label: "Open logs", route: notice.route)]
        notice.buttons += (1...4).map { NoticeButton(id: "\($0)", label: "\($0)", call: button.call) }
        let notices = notices()
        notices.post(notice)
        await notices.done()
        XCTAssertEqual(center.actions(notice.id), ["1", "2", "3", "4"])
    }

    func testRemoveAndKeepOnly() async throws {
        let notices = notices()
        notices.post(try question())
        notices.post(try failed())
        notices.own("shim.update", "Update ready", "", [.install, .later])
        notices.remove(["end-123"])
        await notices.done()
        XCTAssertEqual(center.shown.map(\.identifier), ["need:OVERSIRE-1", "shim.update"])
        notices.keepOnly([])
        await notices.done()
        XCTAssertEqual(center.shown.map(\.identifier), ["shim.update"])
    }

    func testClicks() async throws {
        let notices = notices()
        notices.post(try question())
        notices.post(try failed())
        await notices.done()
        func click(_ id: String, _ action: String, text: String? = nil) async throws {
            let content = try XCTUnwrap(center.shown.first { $0.identifier == id }?.content)
            await notices.handle(action: action, info: content.userInfo, text: text)
            await notices.done()
        }
        try await click("end-123", UNNotificationDefaultActionIdentifier)
        try await click("end-123", "logs")
        try await click("end-123", UNNotificationDismissActionIdentifier)
        try await click("need:OVERSIRE-1", "reply", text: "main")
        XCTAssertEqual(opened, ["run/oversire/cli/123", "run/oversire/cli/123"])
        XCTAssertEqual(posted.map(\.path), ["/v1/notices/need:OVERSIRE-1/press"])
        XCTAssertEqual(posted.first?.button, "reply")
        XCTAssertEqual(posted.first?.text, "text=main")

        let problems: [(String, Error, String, String)] = [
            ("reply", HomeError(status: 500, text: "the agent is gone"), "Reply not sent", "the agent is gone"),
            ("deny", HomeError(status: 409, text: "closed"), "Answer not sent", "This notice is closed."),
        ]
        for (action, error, title, body) in problems {
            refuses = error
            try await click("need:OVERSIRE-1", action, text: "main")
            let shown = try XCTUnwrap(center.shown.first { $0.identifier == "shim.press" }?.content)
            XCTAssertEqual([shown.title, shown.body], [title, body])
        }

        // With no connection, a click opens no page and posts no call.
        state = .offline("mbp")
        opened = []
        posted = []
        refuses = nil
        for action in [UNNotificationDefaultActionIdentifier, "deny"] {
            try await click("need:OVERSIRE-1", action)
        }
        XCTAssertEqual(opened, [])
        XCTAssertEqual(posted.count, 0)
        XCTAssertEqual(center.shown.first { $0.identifier == "shim.offline" }?.content.title, "No connection to mbp")
    }
}
