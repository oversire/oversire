import Foundation

// The test maps and the Verify settings of a repo. A member daemon sends the home routes to the home.
extension DaemonClient {
    /// The maps of one repo, or of all repos with the prefix. A repo with no map gives no entry.
    public func testMaps(repo: String? = nil, prefix: String? = nil) async throws -> TestMapsPage {
        try await get("/v1/test-maps" + Self.query(["repo": repo, "prefix": prefix]))
    }

    /// A 409 (`.vendor(code: "409", …)`) tells that `base` is not the current revision.
    public func saveTestMap(repo: String, base: Int, state: TestMapState, suites: [TestMapSuite], project: String?) async throws -> TestMap {
        try await call("PUT", "/v1/test-maps" + Self.query(["repo": repo]), TestMapPut(base: base, state: state, suites: suites, project: project))
    }

    /// Newest first.
    public func testMapHistory(repo: String, limit: Int) async throws -> [TestMapRevision] {
        let page: TestMapHistory = try await get("/v1/test-maps/history" + Self.query(["repo": repo, "limit": String(limit)]))
        return page.revisions
    }

    public func testMapRevision(repo: String, revision: Int) async throws -> TestMapRevision {
        try await get("/v1/test-maps/revision" + Self.query(["repo": repo, "rev": String(revision)]))
    }

    public func restoreTestMap(repo: String, revision: Int, base: Int, project: String?) async throws -> TestMap {
        try await post("/v1/test-maps/restore" + Self.query(["repo": repo]), TestMapRestore(revision: revision, base: base, project: project))
    }

    public func proposeTestMap(repo: String, _ p: TestMapProposal) async throws -> TestMap {
        try await post("/v1/test-maps/proposal" + Self.query(["repo": repo]), p)
    }

    /// `suites`: an edit of the proposal. A 404 tells that no proposal waits.
    public func decideTestMap(repo: String, base: Int, approve: Bool, suites: [TestMapSuite]?, project: String?) async throws -> TestMap {
        try await post("/v1/test-maps/decide" + Self.query(["repo": repo]), TestMapDecide(approve: approve, base: base, suites: suites, project: project))
    }

    /// Reads the graphs again from the checkout of this daemon. With no checkout, a 404 keeps the daemon text.
    public func refreshTestMap(repo: String) async throws -> TestMapView {
        let (data, resp) = try await exchange(try json("POST", "/v1/test-maps/refresh" + Self.query(["repo": repo]), nil as String?))
        if resp.statusCode == 404, let text = Self.errorText(data) { throw ProviderError.vendor(code: "404", message: text) }
        return try Self.decode(try Self.check(data, resp))
    }

    /// The paths of the checkout of this daemon, for an AI draft.
    public func testMapOutline(repo: String) async throws -> TestMapOutline {
        try await get("/v1/test-maps/outline" + Self.query(["repo": repo]))
    }

    /// The tests that the map selects for a test command in `dir`.
    public func explainTest(dir: String, argv: [String]) async throws -> VerifySelection {
        try await post("/v1/test-maps/explain", TestMapExplain(dir: dir, argv: argv))
    }

    public func verifySettings(repo: String) async throws -> VerifyRepoSettings {
        try await get("/v1/verify/settings" + Self.query(["repo": repo]))
    }

    public func setVerifySettings(_ s: VerifyRepoSettings, project: String?) async throws -> VerifyRepoSettings {
        try await call("PUT", "/v1/verify/settings" + Self.query(["repo": s.repo, "project": project]), s)
    }

    /// The CI workflows of a repo, from the CI book of the daemon.
    public func ciWorkflows(repo: String) async throws -> CIWorkflows {
        try await get("/v1/ci/workflows" + Self.query(["repo": repo]))
    }

    private static func errorText(_ data: Data) -> String? {
        struct Body: Decodable { let error: String }
        return (try? JSONDecoder().decode(Body.self, from: data))?.error
    }
}
