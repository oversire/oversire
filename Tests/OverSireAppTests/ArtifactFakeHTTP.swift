import Foundation
import OverSireCore
import XCTest
@testable import OverSireApp

/// A daemon that answers the artifact routes of one machine, keyed by the host of the URL (OVERSIRE-700).
final class ArtifactFakeHTTP: HTTPTransport, @unchecked Sendable {
    struct Call: Equatable { let method: String; let url: String; let body: Data }

    private let lock = NSLock()
    private var _calls: [Call] = []
    /// host → the rows of GET /v1/artifacts.
    var rows: [String: [ArtifactRow]] = [:]
    /// host → the answer of a PUT /v1/artifact-targets. 0: 200 with the body.
    var putStatus: [String: Int] = [:]
    /// host → the answer of a POST /v1/artifacts/move. 0: 200 with `moveResult[host]`.
    var moveStatus: [String: Int] = [:]
    var moveResult: [String: ArtifactMoveResult] = [:]

    private let enc: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let dec: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    var calls: [Call] { lock.withLock { _calls } }

    func puts() -> [ArtifactTargets] {
        calls.filter { $0.method == "PUT" && $0.url.contains("/v1/artifact-targets") }
            .compactMap { try? dec.decode(ArtifactTargets.self, from: $0.body) }
    }

    func moves() -> [ArtifactMove] {
        calls.filter { $0.method == "POST" && $0.url.contains("/v1/artifacts/move") }
            .compactMap { try? dec.decode(ArtifactMove.self, from: $0.body) }
    }

    func reads() -> [String] { calls.filter { $0.method == "GET" && $0.url.contains("/v1/artifacts?") }.map(\.url) }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let host = request.url?.host ?? ""
        let method = request.httpMethod ?? "GET"
        let url = request.url?.absoluteString ?? ""
        let body = request.httpBody ?? Data()
        lock.withLock { _calls.append(Call(method: method, url: url, body: body)) }
        let path = request.url?.path ?? ""
        let status: Int
        var out = Data()
        switch (method, path) {
        case ("GET", "/v1/artifacts"):
            status = 200
            out = try enc.encode(ArtifactsPage(artifacts: rows[host] ?? []))
        case ("PUT", "/v1/artifact-targets"):
            status = putStatus[host] ?? 200
            if status == 200 { out = body }
        case ("POST", "/v1/artifacts/move"):
            status = moveStatus[host] ?? 200
            if status == 200 { out = try enc.encode(moveResult[host] ?? ArtifactMoveResult(moved: [], kept: [])) }
        default:
            status = 404
        }
        let r = HTTPURLResponse(url: request.url!, statusCode: status == 0 ? 200 : status, httpVersion: nil, headerFields: nil)!
        return (out, r)
    }
}

/// One artifact row of a machine, as the daemon lists it.
func artifactRow(_ key: String, machine: String, target: String) -> ArtifactRow {
    ArtifactRow(key: key, name: "preview", machine: machine, kind: "page", tier: "A", latest: 1, target: target,
                copy: ArtifactCopy(target: target, state: .published, version: 1, at: Date(timeIntervalSince1970: 1_800_000_000)),
                local: "/tmp/\(key)", path: "/tmp/\(key)/index.html", comments: 0, updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
}
