import XCTest
import OverSireCore
import OverSireTestKit
@testable import TrackerPlane

final class PlaneKeyRefTests: XCTestCase {
    let ws = "/api/v1/workspaces/ocral"
    let v2 = "/api/v2/workspaces/ocral"
    let oversirePid = "9ba476d7-ad30-44cf-b9ef-3fa1e42ed926"
    let slingPid = "cc2b9146-9b9c-4323-91ca-7829436687dc"
    let blockerId = "c8a0c7f9-83ef-4d78-bf2b-7ba13911695c"

    private func fixture(_ name: String) throws -> String {
        try String(contentsOf: fixtureDir("plane").appendingPathComponent(name + ".json"), encoding: .utf8)
    }

    private func plane(_ http: RecordedPlane) -> PlaneTracker {
        PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
    }

    private var slingProject: ProjectRef {
        ProjectRef(account: AccountID(provider: .plane, id: "ocral"), id: slingPid, key: "SLING")
    }

    func testRefForKeyFromWorkspaceGet() async throws {
        let http = RecordedPlane()
        let p = plane(http)
        http.on("GET", "\(v2)/work-items/SLING-924/", try fixture("work-item-by-key"))
        let ref = try await p.ref(forKey: "SLING-924")
        XCTAssertEqual(ref?.id, blockerId)
        XCTAssertEqual(ref?.key, "SLING-924")
        XCTAssertEqual(ref?.project.id, slingPid)
        XCTAssertEqual(ref?.project.key, "SLING")
        XCTAssertEqual(http.requests.map { $0.url?.path(percentEncoded: false) }, ["\(v2)/work-items/SLING-924/"])
    }

    func testRefForKeyFromCacheNeedsNoCall() async throws {
        let http = RecordedPlane()
        let p = plane(http)
        p.lastIndex[slingPid] = [ItemStub(id: blockerId, parentId: nil, stateId: nil, activityAt: nil, key: "SLING-924")]
        let ref = try await p.ref(forKey: "sling-924")
        XCTAssertEqual(ref?.id, blockerId)
        XCTAssertEqual(ref?.key, "SLING-924")
        XCTAssertTrue(http.requests.isEmpty, "a hit in the index sends no call")
    }

    func testRefForKeyWithNoProjectIdUsesIdentifier() async throws {
        let http = RecordedPlane()
        let p = plane(http)
        http.on("GET", "\(v2)/work-items/SLING-924/", #"{"id":"\#(blockerId)","sequence_id":924}"#)
        http.on("GET", "\(ws)/projects/", try fixture("projects"))
        let ref = try await p.ref(forKey: "SLING-924")
        XCTAssertEqual(ref?.project.id, slingPid)
        XCTAssertEqual(ref?.project.key, "SLING")
        XCTAssertEqual(ref?.key, "SLING-924")
        XCTAssertEqual(http.requests.map { $0.url?.path(percentEncoded: false) },
                       ["\(v2)/work-items/SLING-924/", "\(ws)/projects/"])
    }

    func testRefForUnknownKeyIsNil() async throws {
        let http = RecordedPlane()
        let p = plane(http)
        http.on("GET", "\(v2)/work-items/SLING-999/", status: 404, #"{"detail":"not found"}"#)
        let ref = try await p.ref(forKey: "SLING-999")
        XCTAssertNil(ref)
    }

    func testRefForBadKeyIsNil() async throws {
        let http = RecordedPlane()
        let p = plane(http)
        let ref = try await p.ref(forKey: "foo bar")
        XCTAssertNil(ref)
        XCTAssertTrue(http.requests.isEmpty)
    }

    func testRefForKeyFillsRefCache() async throws {
        let http = RecordedPlane()
        let p = plane(http)
        http.on("GET", "\(v2)/work-items/SLING-924/", try fixture("work-item-by-key"))
        let found = try await p.ref(forKey: "SLING-924")
        let hit = try XCTUnwrap(found)
        let holder = ItemRef(project: slingProject, id: "h1", key: "SLING-1", url: URL(string: "https://app.plane.so/ocral/browse/SLING-1/")!)
        http.on("GET", "\(ws)/projects/\(slingPid)/work-items/h1/relations/", #"{"blocked_by":["\#(blockerId)"]}"#)
        let before = http.requests.count
        let rels = try await p.relations(of: holder)
        XCTAssertEqual(rels.map(\.item), [hit])
        XCTAssertEqual(http.requests.count, before + 1, "the relations GET is the only call")
    }
}
