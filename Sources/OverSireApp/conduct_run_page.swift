import Cocoa
import OverSireCore

/// The page of one conductor run (OVERSIRE-1151). This first page shows the head line of the run. OVERSIRE-1161 makes
/// the full page here.
final class ConductRunPage: Page {
    private var id: ConductRunID { if case .conductRun(let id) = route { return ConductRunID(rawValue: id) }; return "" }
    private var run: ConductRun? { CONDUCT.run(id) }

    override var watches: DataDomains { [.conduct] }

    override func fingerprint() -> Int? { PageRow.hash([run]) }

    override var titleBar: (title: String, subtitle: String)? {
        run.map { (ConductActions.name($0.scope), $0.scope.title) }
    }

    /// The book reads the run each 10 s while the page shows.
    override func viewDidAppear() {
        super.viewDidAppear()
        CONDUCT.watch(id)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        CONDUCT.unwatch(id)
    }

    override func build(_ col: NSStackView) {
        guard let r = run else {
            col.addFull(PageHeader("Run"))
            col.addFull(EmptyNote("The home daemon has no run \(id.rawValue).", symbol: "exclamationmark.triangle"))
            return
        }
        col.addFull(PageHeader(r.scope.title, caption: Self.head(r)))
    }

    /// "r-4a44bd · epic 4a44bd · 1 of 7 merged · 3 working · conductor opencode glm-5.4 on mbp · started Dec 21, 20:10".
    static func head(_ r: ConductRun) -> String {
        let who = [r.conductor.harness, r.conductor.model].compactMap { $0 }.joined(separator: " ") + " on \(r.machine.rawValue)"
        return ConductActions.line(r) + " · conductor \(who) · started " + r.started.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
