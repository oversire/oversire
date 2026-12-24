import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// An open epic with all items done goes to Done.
final class EpicAutoCloseTests: XCTestCase {
    private var rig: EpicRig!
    private var closer: EpicAutoClose!
    private var dir: URL!

    private func start(items: Int = 2) async throws {
        rig = try await EpicRig(items: items)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("epic-autoclose-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = rig.d.projectStore
        closer = await MainActor.run { EpicAutoClose(path: dir.path + "/epic-autoclose.json", store: store) }
        closer.enabled = { _ in true }
        for i in rig.items { try await rig.fake.setEpic(rig.epic.id, for: i) }
    }

    override func tearDown() async throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func finish(_ i: Int, _ state: String = "s-done") async throws {
        try await rig.fake.update(rig.items[i], ItemPatch(status: state))
    }

    private func epicState() async throws -> EpicState? {
        try await rig.fake.epics(in: rig.fake.project).first { $0.id == rig.epic.id }?.state
    }

    /// Reads the tracker, then runs one check.
    private func poll() async {
        await rig.reload()
        let s = await rig.snapshot()!
        let c = closer!
        await MainActor.run { c.check([s]) }
        let idle = await Wait.until(timeout: .seconds(2)) { await MainActor.run { c.inFlight.isEmpty } }
        XCTAssertTrue(idle, "a write is still in flight")
    }

    func testClosesWhenTheLastItemIsDone() async throws {
        try await start()
        try await finish(0)
        await poll()
        var state = try await epicState()
        XCTAssertNotEqual(state, .done, "one item is open")
        try await finish(1)
        await poll()
        state = try await epicState()
        XCTAssertEqual(state, .done)
        let mark = await rig.mark(rig.epic.id.rawValue)
        XCTAssertEqual(mark?.actorType, .system)
        XCTAssertEqual(mark?.actor, "epic-auto-close")
    }

    func testNoCloseWithNoItems() async throws {
        try await start(items: 0)
        await poll()
        let state = try await epicState()
        XCTAssertNotEqual(state, .done)
        XCTAssertTrue(closer.memory.closed.isEmpty)
    }

    func testReopenStaysOpenUntilAnItemOpens() async throws {
        try await start()
        try await finish(0)
        try await finish(1)
        await poll()
        var state = try await epicState()
        XCTAssertEqual(state, .done)
        let e = try await rig.fake.epics(in: rig.fake.project)[0]
        _ = try await rig.fake.updateEpic(e, EpicPatch(state: .active))
        await poll()
        state = try await epicState()
        XCTAssertEqual(state, .active, "a reopen by hand stays")
        try await finish(1, "s-todo")
        await poll()
        XCTAssertTrue(closer.memory.closed.isEmpty, "an open item clears the mark")
        try await finish(1)
        await poll()
        state = try await epicState()
        XCTAssertEqual(state, .done)
    }

    func testOffForTheProject() async throws {
        try await start()
        try await finish(0)
        try await finish(1)
        closer.enabled = { _ in false }
        await poll()
        let state = try await epicState()
        XCTAssertNotEqual(state, .done)
        XCTAssertTrue(closer.memory.closed.isEmpty)
    }

    func testNoWriteWithoutTheLease() async throws {
        try await start()
        try await finish(0)
        try await finish(1)
        closer.mayAct = { false }
        await poll()
        let state = try await epicState()
        XCTAssertNotEqual(state, .done)
        XCTAssertTrue(closer.memory.closed.isEmpty)
    }

    func testFailedWriteClearsTheMark() async throws {
        try await start()
        let real = await rig.snapshot()!
        let ghost = Epic(id: "ghost", title: "Ghost", state: .active, url: "u", project: real.epics![0].project)
        let item = Item(id: "g1", key: "FAKE-99", title: "One", url: "u", statusOptionId: "s-done", fields: [:], assignees: [], labels: [], author: nil,
                        updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false, body: nil,
                        parentId: nil, epicId: ghost.id, otherEpicIds: nil)
        let s = ProjectSnapshot(summary: real.summary, statusOptions: real.statusOptions, items: [item], fetchedAt: Date(), epics: [ghost])
        let errors = Box<[String]>([])
        closer.onError = { errors.value.append($0) }
        let (c, snap) = (closer!, s)
        await MainActor.run { c.check([snap]) }
        let failed = await Wait.until(timeout: .seconds(2)) { await MainActor.run { !errors.value.isEmpty } }
        XCTAssertTrue(failed)
        XCTAssertEqual(errors.value, ["Epic auto-close: could not close Ghost"])
        XCTAssertTrue(closer.memory.closed.isEmpty)
        let saved = EpicAutoClose.Memory.read(atPath: dir.path + "/epic-autoclose.json")
        XCTAssertEqual(saved?.closed.isEmpty, true)
    }

    func testMemoryPersists() async throws {
        try await start()
        try await finish(0)
        try await finish(1)
        await poll()
        XCTAssertEqual(closer.memory.closed.count, 1)
        let store = rig.d.projectStore
        let path = dir.path + "/epic-autoclose.json"
        let again = await MainActor.run { EpicAutoClose(path: path, store: store) }
        XCTAssertEqual(again.memory, closer.memory)
        XCTAssertEqual(again.closed(on: Date()).count, 1)
        XCTAssertTrue(again.closed(on: Date().addingTimeInterval(-2 * 86400)).isEmpty)
    }

    func testMarkEndsAfterItsLife() async throws {
        try await start()
        try await finish(0)
        try await finish(1)
        await poll()
        XCTAssertEqual(closer.memory.closed.count, 1)
        closer.now = { Date().addingTimeInterval(EpicAutoClose.markLife + 60) }
        await poll()
        XCTAssertTrue(closer.memory.closed.isEmpty)
    }
}

/// A mutable value that a test closure writes and the test reads.
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ v: T) { stored = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}
