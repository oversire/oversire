import XCTest
import OverSireCore
import OverSireTestKit
@testable import TrackerPlane

/// A Plane that keeps relations on both items, like the real one.
final class RelationsPlane: HTTPTransport, @unchecked Sendable {
    static let inverse = ["blocked_by": "blocking", "blocking": "blocked_by", "relates_to": "relates_to"]
    private let lock = NSLock()
    private var rels: [String: [String: [String]]] = [:]
    private var seq: [String: Int] = [:]
    private(set) var requests: [String] = []

    init(items: [String: Int]) { seq = items }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path(percentEncoded: false) ?? ""
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let parts = path.split(separator: "/").map(String.init)
        let (status, out): (Int, Any) = lock.withLock {
            requests.append(method + " " + path)
            if method == "POST", parts.last == "issues" {
                let id = "new-\(seq.count)"
                seq[id] = 100 + seq.count
                return (201, ["id": id, "sequence_id": seq[id]!])
            }
            guard let w = parts.firstIndex(of: "work-items"), w + 1 < parts.count else { return (404, ["detail": "no route"]) }
            let id = parts[w + 1]
            if parts.last == id {
                guard let s = seq[id] else { return (404, ["detail": "not found"]) }
                return (200, ["id": id, "sequence_id": s])
            }
            switch (method, parts.last) {
            case ("GET", "relations"?):
                var o: [String: [String]] = [:]
                for t in ["blocking", "blocked_by", "duplicate", "relates_to", "start_after", "start_before", "finish_after", "finish_before"] {
                    o[t] = rels[id]?[t] ?? []
                }
                return (200, o)
            case ("POST", "relations"?):
                let type = body["relation_type"] as? String ?? ""
                for other in body["issues"] as? [String] ?? [] {
                    rels[id, default: [:]][type, default: []].append(other)
                    rels[other, default: [:]][Self.inverse[type] ?? type, default: []].append(id)
                }
                return (201, [[Any]]())
            case ("POST", "remove"?):
                let other = body["related_issue"] as? String ?? ""
                for t in rels[id]?.keys.map({ $0 }) ?? [] { rels[id]?[t]?.removeAll { $0 == other } }
                for t in rels[other]?.keys.map({ $0 }) ?? [] { rels[other]?[t]?.removeAll { $0 == id } }
                return (204, NSNull())
            default:
                return (404, ["detail": "no route"])
            }
        }
        let data = out is NSNull ? Data() : try JSONSerialization.data(withJSONObject: out)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

final class PlaneRelationsTests: XCTestCase {
    let pid = "9ba476d7-ad30-44cf-b9ef-3fa1e42ed926"
    let ws = "/api/v1/workspaces/ocral"

    private func ref(_ plane: PlaneTracker, _ id: String, _ key: String) -> ItemRef {
        ItemRef(project: ProjectRef(account: plane.account, id: pid, key: "OVERSIRE"), id: id, key: key,
                url: URL(string: "https://app.plane.so/ocral/browse/\(key)/")!)
    }

    /// Answers recorded read-only from the real OVERSIRE-82.
    func testRelationsFromRecordedAnswers() async throws {
        let http = RecordedPlane()
        let plane = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
        let dir = fixtureDir("plane")
        func fixture(_ name: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(name + ".json"), encoding: .utf8) }
        let item = ref(plane, "3cb742b5-53fb-4ba7-a0da-0984f3f8b163", "OVERSIRE-82")
        let base = "\(ws)/projects/\(pid)/work-items/"
        http.on("GET", base + item.id + "/relations/", try fixture("relations"))
        http.on("GET", base + "2a8bef3d-61fd-48c6-93e0-5df1836b50d5/", try fixture("item-80"))
        http.on("GET", base + "dacfb6d2-fbf5-469a-adc1-aabe33eacb73/", try fixture("item-88"))

        let rels = try await plane.relations(of: item)
        XCTAssertEqual(rels.map(\.kind), [.blockedBy, .blocks])
        XCTAssertEqual(rels.map(\.item.key), ["OVERSIRE-80", "OVERSIRE-88"])
        XCTAssertEqual(rels.first?.item.url.absoluteString, "https://app.plane.so/ocral/browse/OVERSIRE-80/")
        _ = try await plane.relations(of: item)
        XCTAssertEqual(http.requests.filter { $0.url?.path(percentEncoded: false).hasSuffix("-5df1836b50d5/") == true }.count, 1, "a resolved key is kept")
    }

    func testUnknownItemIsDroppedAndRemembered() async throws {
        let http = RecordedPlane()
        let plane = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
        let dir = fixtureDir("plane")
        let projects = try String(contentsOf: dir.appendingPathComponent("projects.json"), encoding: .utf8)
        let item = ref(plane, "a", "OVERSIRE-1")
        http.on("GET", "\(ws)/projects/\(pid)/work-items/a/relations/", #"{"blocked_by":["x"],"duplicate":["d"],"start_after":["s"]}"#)
        http.on("GET", "\(ws)/projects/", projects)
        let rels = try await plane.relations(of: item)
        XCTAssertTrue(rels.isEmpty, "x and d have no answer (404), start_after drops")
        XCTAssertNotNil(plane.refMisses["x"])
        func itemGETs() -> Int {
            http.requests.filter {
                let p = $0.url?.path(percentEncoded: false) ?? ""
                return p.contains("/work-items/x/") && !p.hasSuffix("/relations/")
            }.count
        }
        let first = itemGETs()
        XCTAssertEqual(first, 3, "one GET in the project, then one in each other project")
        _ = try await plane.relations(of: item)
        XCTAssertEqual(itemGETs(), first, "a miss is remembered for an hour")
        plane.refMisses["x"] = Date().addingTimeInterval(-PlaneTracker.refMissMaxAge - 1)
        _ = try await plane.relations(of: item)
        XCTAssertEqual(itemGETs(), first * 2, "an aged miss probes again")
    }

    func testCrossProjectBlockerResolvesInItsProject() async throws {
        let http = RecordedPlane()
        let plane = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
        let dir = fixtureDir("plane")
        func fixture(_ name: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(name + ".json"), encoding: .utf8) }
        let holderId = "219ebd08-7d4d-4f0a-880b-49c4a7e6028f"
        let slingId = "cc2b9146-9b9c-4323-91ca-7829436687dc"
        let blockerId = "c8a0c7f9-83ef-4d78-bf2b-7ba13911695c"
        let item = ref(plane, holderId, "OVERSIRE-1039")
        http.on("GET", "\(ws)/projects/\(pid)/work-items/\(holderId)/relations/", try fixture("relations-cross"))
        http.on("GET", "\(ws)/projects/\(pid)/work-items/a041a479-0dfb-4ea7-8b88-01f5f728df05/", #"{"id":"a041a479-0dfb-4ea7-8b88-01f5f728df05","sequence_id":1037}"#)
        http.on("GET", "\(ws)/projects/", try fixture("projects"))
        http.on("GET", "\(ws)/projects/\(slingId)/work-items/\(blockerId)/", try fixture("item-cross"))
        let rels = try await plane.relations(of: item)
        let sling = rels.filter { $0.kind == .blockedBy && $0.item.key == "SLING-924" }
        XCTAssertEqual(sling.count, 1)
        XCTAssertEqual(sling.first?.item.project.id, slingId)
        XCTAssertEqual(sling.first?.item.project.key, "SLING")
        XCTAssertTrue(rels.contains { $0.kind == .blockedBy && $0.item.key == "OVERSIRE-1037" })
        func itemGETs() -> Int {
            http.requests.filter {
                let p = $0.url?.path(percentEncoded: false) ?? ""
                return p.contains("/work-items/") && !p.hasSuffix("/relations/")
            }.count
        }
        let first = itemGETs()
        _ = try await plane.relations(of: item)
        XCTAssertEqual(itemGETs(), first, "a second read sends no item GET")
    }

    func testCrossProjectBlockerFromIndexNeedsNoCall() async throws {
        let http = RecordedPlane()
        let plane = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
        let item = ref(plane, "a", "OVERSIRE-1")
        let slingId = "cc2b9146-9b9c-4323-91ca-7829436687dc"
        let blockerId = "c8a0c7f9-83ef-4d78-bf2b-7ba13911695c"
        http.on("GET", "\(ws)/projects/\(pid)/work-items/a/relations/", #"{"blocked_by":["c8a0c7f9-83ef-4d78-bf2b-7ba13911695c"]}"#)
        plane.lastIndex[slingId] = [ItemStub(id: blockerId, parentId: nil, stateId: nil, activityAt: nil, key: "SLING-924")]
        let rels = try await plane.relations(of: item)
        XCTAssertEqual(rels.map(\.item.key), ["SLING-924"])
        XCTAssertEqual(rels.first?.item.project.id, slingId)
        XCTAssertEqual(http.requests.count, 1, "the index stub needs no call")
    }

    func testProbeLimit() async throws {
        let http = RecordedPlane()
        let plane = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
        let item = ref(plane, "a", "OVERSIRE-1")
        let rows = (1...12).map { #"{"id":"P\#($0)","name":"P\#($0)","identifier":"P\#($0)","archived_at":null}"# }.joined(separator: ",")
        http.on("GET", "\(ws)/projects/", #"{"results":[\#(rows)]}"#)
        http.on("GET", "\(ws)/projects/\(pid)/work-items/a/relations/", #"{"blocked_by":["x"]}"#)
        let rels = try await plane.relations(of: item)
        XCTAssertTrue(rels.isEmpty)
        XCTAssertNil(plane.refMisses["x"], "the probe limit reached first records no miss")
        let probes = http.requests.filter {
            let p = $0.url?.path(percentEncoded: false) ?? ""
            return p.contains("/work-items/x/") && !p.contains("/projects/\(pid)/")
        }
        XCTAssertLessThanOrEqual(probes.count, PlaneTracker.refProbeLimit)
        XCTAssertEqual(probes.count, PlaneTracker.refProbeLimit)
    }

    func testProjectsListOnce() async throws {
        let http = RecordedPlane()
        let plane = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
        let dir = fixtureDir("plane")
        let projects = try String(contentsOf: dir.appendingPathComponent("projects.json"), encoding: .utf8)
        http.on("GET", "\(ws)/projects/", projects)
        let a = ref(plane, "a", "OVERSIRE-1"), b = ref(plane, "b", "OVERSIRE-2")
        http.on("GET", "\(ws)/projects/\(pid)/work-items/a/relations/", #"{"blocked_by":["x"]}"#)
        http.on("GET", "\(ws)/projects/\(pid)/work-items/b/relations/", #"{"blocked_by":["y"]}"#)
        _ = try await plane.relations(of: a)
        _ = try await plane.relations(of: b)
        let projectGETs = http.requests.filter { ($0.url?.path(percentEncoded: false) ?? "") == "\(ws)/projects/" }.count
        XCTAssertEqual(projectGETs, 1, "the project list is read once")

        let failing = RecordedPlane()
        let other = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: failing)
        failing.on("GET", "\(ws)/projects/\(pid)/work-items/a/relations/", #"{"blocked_by":["z"]}"#)
        failing.on("GET", "\(ws)/projects/", status: 500, #"{"detail":"boom"}"#)
        let none = try await other.relations(of: a)
        XCTAssertTrue(none.isEmpty, "a failed projects GET does not fail the read")
    }

    func testRateLimitDuringProbeFailsTheRead() async throws {
        let http = RecordedPlane()
        let plane = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
        let dir = fixtureDir("plane")
        let projects = try String(contentsOf: dir.appendingPathComponent("projects.json"), encoding: .utf8)
        let item = ref(plane, "a", "OVERSIRE-1")
        let slingId = "cc2b9146-9b9c-4323-91ca-7829436687dc"
        http.on("GET", "\(ws)/projects/\(pid)/work-items/a/relations/", #"{"blocked_by":["x"]}"#)
        http.on("GET", "\(ws)/projects/", projects)
        http.on("GET", "\(ws)/projects/\(slingId)/work-items/x/", status: 429, "{}")
        do {
            _ = try await plane.relations(of: item)
            XCTFail("no error for the rate limit")
        } catch let e as ProviderError {
            guard case .rateLimited = e else { return XCTFail("wrong error \(e)") }
        }
    }

    func testApplyBodies() async throws {
        let http = RecordedPlane()
        let plane = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
        let a = ref(plane, "a", "OVERSIRE-1"), b = ref(plane, "b", "OVERSIRE-2"), c = ref(plane, "c", "OVERSIRE-3")
        let path = "\(ws)/projects/\(pid)/work-items/a/relations/"
        http.on("POST", path, status: 201, "[]")
        http.on("POST", path + "remove/", status: 204, "")
        try await plane.apply(RelationPatch(add: [ItemRelation(kind: .blockedBy, item: b), ItemRelation(kind: .blockedBy, item: c)],
                                            remove: [ItemRelation(kind: .relatesTo, item: c)]), to: a)
        let add = try XCTUnwrap(http.body("POST", path))
        XCTAssertEqual(add["relation_type"] as? String, "blocked_by")
        XCTAssertEqual(add["issues"] as? [String], ["b", "c"])
        XCTAssertEqual(http.body("POST", path + "remove/")?["related_issue"] as? String, "c")
        let order = http.requests.map { $0.url?.path(percentEncoded: false) ?? "" }
        XCTAssertEqual(order, [path, path + "remove/"], "add before remove")
    }

    // The shape of a live GET of OVERSIRE-82 (2026-10-25): each Plane type is a list of item ids. Plane lists a duplicate on both items.
    func testDuplicateReadsAndWrites() async throws {
        let http = RecordedPlane()
        let plane = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
        let base = "\(ws)/projects/\(pid)/work-items/"
        let a = ref(plane, "a", "OVERSIRE-402"), b = ref(plane, "b", "OVERSIRE-398")
        http.on("GET", base + "a/relations/", #"{"blocked_by":[],"blocking":[],"duplicate":["b"],"finish_after":[],"finish_before":[],"relates_to":[],"start_after":[],"start_before":[]}"#)
        http.on("GET", base + "b/", #"{"id":"b","sequence_id":398}"#)
        let rels = try await plane.relations(of: a)
        XCTAssertEqual(rels, [ItemRelation(kind: .duplicate, item: b)])

        http.on("POST", base + "b/relations/", status: 201, "[]")
        try await plane.apply(RelationPatch(add: [ItemRelation(kind: .duplicate, item: a)]), to: b)
        let add = try XCTUnwrap(http.body("POST", base + "b/relations/"))
        XCTAssertEqual(add["relation_type"] as? String, "duplicate")
        XCTAssertEqual(add["issues"] as? [String], ["a"])
        XCTAssertEqual(RelationKind.duplicate.inverse, .duplicate)
    }

    func testConformance() async {
        let http = RelationsPlane(items: ["a": 1])
        let plane = PlaneTracker(workspace: PlaneWorkspace(slug: "ocral"), token: "tok", http: http)
        let item = ref(plane, "a", "OVERSIRE-1")
        let r = await TrackerConformance.relations(plane, item: item, project: item.project)
        XCTAssertTrue(r.passed, r.description)
        XCTAssertTrue(ProviderConformance.capabilities(plane).passed)
        XCTAssertTrue(plane.capabilities.contains(.relations))
    }
}
