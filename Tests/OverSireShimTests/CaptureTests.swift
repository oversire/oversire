import XCTest

@testable import OverSireShim

final class GeometryTests: XCTestCase {
    func testPixels() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Left of the main screen and higher up.
        let second = CGRect(x: -1920, y: 300, width: 1920, height: 1080)
        let onSecond = CGRect(x: -1900, y: 300 + 1080 - 30 - 100, width: 400, height: 100)
        let cases: [(String, CGRect, CGRect, CGFloat, CGRect)] = [
            ("scale 2", CGRect(x: 100, y: 900 - 50 - 200, width: 300, height: 200), main, 2, CGRect(x: 200, y: 100, width: 600, height: 400)),
            ("a second display", onSecond, second, 1, CGRect(x: 20, y: 30, width: 400, height: 100)),
            ("a second display at scale 2", onSecond, second, 2, CGRect(x: 40, y: 60, width: 800, height: 200)),
            ("cut at the edge", CGRect(x: 1400, y: 800, width: 300, height: 300), main, 2, CGRect(x: 2800, y: 0, width: 80, height: 200)),
        ]
        for (name, r, display, scale, want) in cases {
            XCTAssertEqual(SnapGeometry.pixels(r, display: display, scale: scale), want, name)
        }
    }

    func testDisplayWithTheCenter() {
        let frames = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
        XCTAssertEqual(SnapGeometry.display(for: CGRect(x: 900, y: 100, width: 400, height: 100), in: frames), 1)
        XCTAssertEqual(SnapGeometry.display(for: CGRect(x: 700, y: 100, width: 400, height: 100), in: frames), 0)
        XCTAssertNil(SnapGeometry.display(for: CGRect(x: 5000, y: 0, width: 10, height: 10), in: frames))
    }

    func testWindowListRectBecomesCocoa() {
        XCTAssertEqual(SnapGeometry.cocoa(CGRect(x: 10, y: 20, width: 100, height: 50), mainHeight: 900),
                       CGRect(x: 10, y: 830, width: 100, height: 50))
    }
}

final class OutboxTests: XCTestCase {
    /// The home: it takes a shot, or gives the error.
    private actor Uploads {
        var error: Error?
        var group = "g1"
        private(set) var took: [Shot] = []
        private(set) var problems: [Outbox.Problem] = []

        func answer(_ error: Error?, group: String = "g1") { (self.error, self.group) = (error, group) }
        func report(_ problem: Outbox.Problem) { problems.append(problem) }

        func upload(_ shot: Shot) throws -> String {
            if let error { throw error }
            took.append(shot)
            return "basket-1"
        }
    }

    private let offline: Error = URLError(.cannotConnectToHost)
    private let shot = Shot(data: Data("png".utf8), app: "Safari", title: "Jobs", kind: "area")

    private func outbox(_ uploads: Uploads, most: (Int, Int) = (20, 200 << 20)) throws -> Outbox {
        Outbox(dir: try scratch().appendingPathComponent("unsent"), most: most, group: { await uploads.group },
               upload: { try await uploads.upload($0) }, report: { await uploads.report($0) })
    }

    private func files(_ outbox: Outbox) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: outbox.dir.path)) ?? []).sorted()
    }

    func testUnsentShotGoesOutAtTheNextConnect() async throws {
        let uploads = Uploads()
        let outbox = try outbox(uploads)
        await uploads.answer(offline)
        let basket = await outbox.send(shot)
        XCTAssertNil(basket)
        XCTAssertEqual(files(outbox).count, 2)
        for file in [""] + files(outbox) {
            let mode = try FileManager.default.attributesOfItem(atPath: outbox.dir.appendingPathComponent(file).path)[.posixPermissions]
            XCTAssertEqual(mode as? Int, file.isEmpty ? 0o700 : 0o600, file)
        }
        // Not to the home of another group.
        await uploads.answer(nil, group: "g2")
        await outbox.flush()
        var took = await uploads.took
        XCTAssertEqual(took, [])
        await uploads.answer(nil)
        await outbox.flush()
        took = await uploads.took
        XCTAssertEqual(took, [shot])
        XCTAssertEqual(files(outbox), [])
        let problems = await uploads.problems
        XCTAssertEqual(problems, [.kept])
    }

    func testRefusedShotStaysWithNoRetry() async throws {
        let uploads = Uploads()
        let outbox = try outbox(uploads)
        await uploads.answer(offline)
        _ = await outbox.send(shot)
        await uploads.answer(HomeError(status: 400, text: "not an image"))
        await outbox.flush()
        await uploads.answer(nil)
        await outbox.flush()
        let took = await uploads.took
        XCTAssertEqual(took, [])
        let problems = await uploads.problems
        guard case .rejected(let file, let text) = try XCTUnwrap(problems.last) else { return XCTFail("\(problems)") }
        XCTAssertEqual(text, "not an image")
        await outbox.delete("/etc/hosts")
        XCTAssertEqual(files(outbox).count, 2)
        await outbox.delete(file)
        XCTAssertEqual(files(outbox), [])
    }

    func testFullFolderKeepsNoMore() async throws {
        for (name, most) in [("shots", (1, 100)), ("bytes", (20, 5))] {
            let uploads = Uploads()
            let outbox = try outbox(uploads, most: most)
            await uploads.answer(offline)
            _ = await outbox.send(shot)
            _ = await outbox.send(shot)
            XCTAssertEqual(files(outbox).count, 2, name)
            let problems = await uploads.problems
            XCTAssertEqual(problems, [.kept, .full], name)
        }
    }
}
