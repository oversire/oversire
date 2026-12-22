import Cocoa
import OverSireCore

// ─── --uishots: conductor runs (OVERSIRE-1151) ───────────────────────────────
// The two runs of the boards "Run page, pace holds" and "Run page, workers parked", from the contract fixtures.
// The books are frozen: no network call runs.

extension UIShots {
    /// The id of the sample run of the run page: the held run of the board.
    static let runID = "r-4a44bd"

    /// A run of a contract fixture conduct-run/<name>. Nil when the file is missing.
    static func conductRun(_ name: String, file: String = #filePath) -> ConductRun? {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return (try? Data(contentsOf: root.appendingPathComponent("Contract/fixtures/conduct-run/\(name).json"))).flatMap { try? DaemonClient.decode($0) }
    }

    /// The held run of the board "Run page, pace holds" as the sample run, and a parked copy under a second id.
    /// With `pace`, the limits hold the pace rows of the boards for the run scenes. The other scenes keep no limits.
    func seedConductRuns(pace: Bool) {
        MainActor.assumeIsolated {
            guard let held = UIShots.conductRun("held"), var parked = UIShots.conductRun("parked") else { print("UISHOTS runs: no fixtures"); return }
            parked.id = ConductRunID(rawValue: UIShots.runID + "-2")
            CONDUCT.apply(held)
            CONDUCT.apply(parked)
            if pace { LIMITS.set(page: UIShots.paceAccounts(), pace: UIShots.runPace(parked: false), sessions: UIShots.paceSessions(), status: .ok, frozen: true) }
        }
    }

    /// The scene conduct-run-parked: the board "Run page, workers parked". The run is paused, so the head shows Resume run,
    /// and the pace is at the reserve. The book keeps this copy: it is newer than the seed.
    func conductRunParkedScene(in w: AppWindow) {
        MainActor.assumeIsolated {
            guard var parked = UIShots.conductRun("parked") else { print("UISHOTS runs: no fixtures"); return }
            parked.id = ConductRunID(rawValue: UIShots.runID + "-2")
            parked.state = .paused
            parked.reason = "Paused by you."
            parked.updated = Date()
            CONDUCT.apply(parked)
            LIMITS.set(page: UIShots.paceAccounts(), pace: UIShots.runPace(parked: true), sessions: UIShots.paceSessions(), status: .ok, frozen: true)
            w.router.go(.conductRun(parked.id.rawValue))
        }
    }

    /// The pace of the run scenes: the GLM account of the limits scene as the boards show it. Held: 45% of the 5 h window,
    /// the line at 29%, back on pace in 62 min, reset in 3 h 13 min. Parked: 80%, at the reserve, reset in 63 min.
    /// The account matches the run by its defined id, `opencode:glm`.
    static func runPace(parked: Bool, now: Date = Date()) -> PacePage {
        var page = pacePage("limits-pace", now: now)!
        let at = { (m: Double) in now.addingTimeInterval(m * 60) }
        let reset = at(parked ? 63 : 193), used = parked ? 80.0 : 45.0, level: PaceLevel = parked ? .atReserve : .ahead
        let window = PaceWindow(ref: "five_hour", minutes: 300, used: used, line: 29, reserve: 20, headroom: 100 - 20 - used, state: level,
                                resetsAt: reset, until: parked ? reset : at(62), reserveAt: parked ? nil : at(15))
        page.accounts[0] = PaceState(account: glmAccount, harness: "opencode", plan: "GLM Coding Max", defined: "opencode:glm", machines: ["mbp"], state: level,
                                     worst: "five_hour", line: 29, used: used, headroom: 100 - 29 - used, until: window.until, wakeAt: parked ? reset : nil, since: at(-50),
                                     reserve: page.settings.reserve, windows: [window, page.accounts[0].windows[1]])
        return page
    }
}
