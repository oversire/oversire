import AppKit
import OverSireCore

// ┊ OVERSIRE-702 What the ticket panel does with an artifact: open, copy, share, move, publish and show the versions ┊

/// The actions of the artifact rows of the ticket panel (OVERSIRE-702). Each call goes to the daemon of the machine of
/// the row, which keeps the bundle and the record. Tests inject the client, the opener, the clipboard, the question and
/// the notes.
struct ArtifactActions {
    /// The daemon of a machine. Nil: the machine is not in the group.
    let client: (String) -> DaemonClient?
    let open: (URL) -> Void
    let copy: (String) -> Void
    /// A question with Yes and Cancel: the title, then the info.
    let confirm: (String, String) async -> Bool
    let tell: (String) -> Void
    /// The defined accounts of Claude, for the words of the targets.
    var accounts: () -> [AgentAccountDef] = { [] }
    /// The name of this Mac in the group. The path of a row of another machine shows its machine.
    var thisMachine = ""
    /// Opens the viewer window of a row. The app sets the viewer; tests inject it.
    var view: (ArtifactRow) -> Void = { _ in }

    init(client: @escaping (String) -> DaemonClient?, open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
         copy: @escaping (String) -> Void = RowActions.copy, confirm: @escaping (String, String) async -> Bool,
         tell: @escaping (String) -> Void) {
        self.client = client
        self.open = open
        self.copy = copy
        self.confirm = confirm
        self.tell = tell
    }

    /// The words of a target, with the display label of a Claude account.
    func title(_ target: String) -> String { ArtifactTargetText.title(target, accounts: accounts()) }

    /// The link of the copy of a row. For This Mac it is the stable link of the artifact: the daemon gives only
    /// stable links (OVERSIRE-988), and a row of an old daemon holds a cap that dies. Else it is the link of the
    /// target.
    static func link(_ row: ArtifactRow) -> String? {
        if row.copy?.target == "mac", !row.local.isEmpty { return row.local }
        return row.copy?.url
    }

    /// Opens the copy on its target in the browser.
    func open(_ row: ArtifactRow) {
        guard let u = Self.link(row).flatMap(URL.init(string:)) else { tell("\(row.name) has no link yet."); return }
        open(u)
    }

    /// Opens the stored bundle of the latest version through This Mac.
    func openLocal(_ row: ArtifactRow) {
        guard let u = URL(string: row.local) else { return }
        open(u)
    }

    /// Copies the link of the copy.
    func copyLink(_ row: ArtifactRow) { copy(Self.link(row) ?? row.local) }

    /// Copies the path of the bundle, with its machine when it is not on this Mac.
    func copyPath(_ row: ArtifactRow) {
        guard let path = row.path else { return }
        copy(row.machine == thisMachine ? path : "\(row.machine):\(path)")
    }

    /// Opens the Claude page, then asks whether the person shared it with the org. Yes marks the copy as shared.
    @MainActor
    func share(_ row: ArtifactRow) async {
        open(row)
        guard await confirm("Did you share \(row.name) with the org in claude.ai?",
                            "Yes marks the copy as shared. The row then shows Open in place of Share.") else { return }
        guard let c = client(row.machine) else { tell("\(row.machine) is not in the group."); return }
        do { _ = try await c.artifactShared(row.id) }
        catch { tell(Self.text(error)) }
    }

    /// Copies a tailnet link of the latest version: the active share of that version, or a new one. The daemon writes
    /// the event. An old daemon answers 404, which the app cannot tell from an unknown artifact: it says to update.
    @MainActor
    func copyTailnetLink(_ row: ArtifactRow) async {
        guard let c = client(row.machine) else { tell("\(row.machine) is not in the group."); return }
        do {
            let share = try await c.makeArtifactShare(row.id, ArtifactShareNew(scope: .tailnet, reuse: true))
            copy(share.url)
            tell("Copied a tailnet link of \(row.name). It opens on each device of your Tailscale network.")
        } catch {
            tell(Self.tailnetLinkError(error, machine: row.machine))
        }
    }

    /// The text of a failed share link: an old daemon or an unknown artifact asks to update the daemon, else the text
    /// of the error.
    static func tailnetLinkError(_ error: Error, machine: String) -> String {
        if case ProviderError.notFound = error {
            return "Could not make a link on \(machine). Update the daemon if it is older than this app."
        }
        return text(error)
    }

    /// Asks, then moves the artifact to the target on the machine of the row. A kept artifact tells its reason.
    @MainActor
    func move(_ row: ArtifactRow, to target: String) async {
        guard await confirm("Move \(row.name) to \(title(target))?",
                            "The copy on \(title(row.target)) goes away when the move works. The files stay on \(row.machine).") else { return }
        guard let c = client(row.machine) else { tell("\(row.machine) is not in the group."); return }
        do {
            let r = try await c.moveArtifacts(ArtifactMove(to: target, id: row.id))
            if let kept = r.kept.first { tell("Kept on \(title(row.target)): \(kept.next.reason ?? kept.next.next)") }
        } catch { tell(Self.text(error)) }
    }

    /// Publishes the latest version again, and tells what the daemon does next.
    @MainActor
    func publishAgain(_ row: ArtifactRow) async {
        guard let c = client(row.machine) else { tell("\(row.machine) is not in the group."); return }
        do {
            let a = try await c.publishArtifact(row.id)
            switch a.next.next {
            case "waiting": tell("Waiting for \(title(a.artifact.target)) · v\(a.version)" + (a.next.reason.map { " · \($0)" } ?? ""))
            case "refused": tell("Not published · \(a.next.reason ?? "The target refused it.")")
            default: tell("Published · v\(a.version)")
            }
        } catch { tell(Self.text(error)) }
    }

    /// One line of the versions: "v3 · 2 h ago · claude s1 · 12 files". A label comes after the number: "v5 · snapshot · …".
    struct VersionLine {
        let text: String
        /// Opens the stored bundle of the version through This Mac.
        let open: () -> Void
    }

    /// Reads the versions and shows them under `view`. A click opens the stored bundle of that version. A view that is
    /// in no window shows no popover, for tests.
    @MainActor
    @discardableResult
    func showVersions(_ row: ArtifactRow, from view: NSView, now: Date = Date()) async -> [VersionLine] {
        guard let c = client(row.machine) else { tell("\(row.machine) is not in the group."); return [] }
        do {
            let d = try await c.artifact(row.id)
            let lines = d.versions.map { v in
                VersionLine(text: "\(v.listTitle) · \(MachinesModel.ago(v.at, now: now)) · \(v.by) · \(v.files) file\(v.files == 1 ? "" : "s")") {
                    if let u = v.local.flatMap(URL.init(string:)) { self.open(u) }
                }
            }
            if view.window != nil, !lines.isEmpty { Self.popover(lines, name: row.name, from: view) }
            return lines
        } catch {
            tell(Self.text(error))
            return []
        }
    }

    /// Reads the link page of the row and shows the picker of the running sessions under `view` (OVERSIRE-1124). A
    /// view that is in no window shows no menu, for tests. Gives the menu, or nil when the read failed.
    @MainActor
    @discardableResult
    func linkSession(_ row: ArtifactRow, from view: NSView, now: Date = Date()) async -> NSMenu? {
        guard let c = client(row.machine) else { tell("\(row.machine) is not in the group."); return nil }
        do {
            let page = try await c.artifactSession(row.id)
            let post: (ArtifactSessionSet) -> Void = { s in
                Task {
                    do { _ = try await c.setArtifactSession(row.id, s) } catch { self.tell(Self.text(error)) }
                }
            }
            let menu = ArtifactSessionPicker.menu(page, machine: row.machine, now: now,
                                                 pick: { post(ArtifactSessionSet(session: $0)) }, clear: { post(ArtifactSessionSet(clear: true)) })
            if view.window != nil { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 3), in: view) }
            return menu
        } catch {
            tell(Self.text(error))
            return nil
        }
    }

    static func text(_ error: Error) -> String { (error as? ProviderError)?.message ?? String(describing: error) }

    /// A popover with one link per version, under the view.
    private static func popover(_ lines: [VersionLine], name: String, from view: NSView) {
        let list = NSStackView(v: [], spacing: 2)
        for l in lines {
            let b = ActionButton(l.text, style: .link) { l.open() }
            b.setAccessibilityLabel("Open version \(l.text) of \(name)")
            list.addArrangedSubview(b)
        }
        let box = NSStackView(v: [list], spacing: 0)
        box.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        let p = NSPopover()
        p.contentViewController = NSViewController()
        p.contentViewController?.view = box
        p.behavior = .transient
        p.contentSize = box.fittingSize
        p.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }
}

extension ArtifactActions {
    /// The actions of the app: the daemon of the machine of the row, the browser, the clipboard, a modal question for
    /// each ask, and the defined accounts of Claude of the catalog.
    @MainActor
    static func live(data: AppData) -> ArtifactActions {
        var a = ArtifactActions(client: { machine in
            MainActor.assumeIsolated {
                guard let hub = ENV.machines, let l = hub.active.first(where: { $0.machine == machine }) else { return nil }
                return l.local ? hub.local : l.client(http: hub.http)
            }
        }, confirm: { title, info in
            await MainActor.run { AlertConfirm.run(.init(title: title, info: info, buttons: ["Yes", "Cancel"])).button == 0 }
        }, tell: { text in
            MainActor.assumeIsolated { AlertConfirm.tell(text, in: nil) }
        })
        a.accounts = { data.agentCatalog.accounts.claudeDefined }
        a.thisMachine = data.agentPlaces.this
        a.view = { row in ArtifactViewerWindow.show(row, client: a.client(row.machine)) }
        return a
    }
}
