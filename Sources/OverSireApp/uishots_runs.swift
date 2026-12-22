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
            if pace { LIMITS.set(page: UIShots.paceAccounts(), pace: UIShots.pacePage("limits-pace"), sessions: UIShots.paceSessions(), status: .ok, frozen: true) }
        }
    }
}
