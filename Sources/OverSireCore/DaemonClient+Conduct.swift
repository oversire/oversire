import Foundation

// The conductor runs of the home daemon (conduct.json, OVERSIRE-1149). Member routes: a member daemon sends them to home.
// A write from an app goes to the home daemon itself. A launch goes to the daemon of the conductor machine.
extension DaemonClient {
    /// The runs of home. `open`: only the runs that can go on. An old home throws `ProviderError.notFound`.
    public func conductRuns(open: Bool) async throws -> [ConductRun] {
        try await get("/v1/runs" + Self.query(["open": open ? "1" : nil]))
    }

    /// 404: the daemon has no run with this id.
    public func conductRun(_ id: ConductRunID) async throws -> ConductRun {
        try await get("/v1/runs/\(Self.escape(id.rawValue))")
    }

    /// The plan of a start. It starts nothing. Errors: `vendor` with code "400" and the text of the daemon.
    public func previewRun(_ s: ConductStart) async throws -> ConductPreview {
        var s = s
        s.dryRun = true
        s.launch = nil
        return try await post("/v1/runs", s)
    }

    /// Asks this daemon to start the conductor session. The run record appears when the conductor runs the start.
    /// Errors: `vendor` with code "400" (a bad conductor or machine), "409" (an open run on the scope, or this is
    /// not the daemon of `s.machine`).
    public func launchRun(_ s: ConductStart) async throws -> ConductLaunched {
        var s = s
        s.dryRun = nil
        s.launch = true
        return try await post("/v1/runs", s)
    }

    /// Pauses, resumes or stops a run. 409: the run is in the wrong state.
    public func act(_ a: ConductAction, on id: ConductRunID) async throws -> ConductRun {
        try await post("/v1/runs/\(Self.escape(id.rawValue))/\(a.rawValue)", [String: String]())
    }
}

/// A change of the state of a run. The raw value is the route under `/v1/runs/{id}`.
public enum ConductAction: String, Sendable, CaseIterable {
    case pause, resume, stop
}
