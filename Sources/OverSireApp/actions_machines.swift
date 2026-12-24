import Cocoa
import OverSireCore
import OverSireSync
import OverSireAI

/// What the mode switch does outside the config: the event, the restart and the wait between them.
struct ModeSwitch {
    /// The Mode row of the Machines page.
    var state: @MainActor () -> MachinesModel.Mode = { MachinesController.shared.model.mode }
    var write: (AppMode) -> Void = { MODE = $0; saveConfig() }
    var desk: () -> EventDesk = { EVENTS }
    var relaunch: () -> Void = { try? Relauncher(appURL: Bundle.main.bundleURL).relaunch() }
    /// The event leaves the app before the restart.
    var settle: () async -> Void = { try? await Task.sleep(nanoseconds: 800_000_000) }
}

// The "My machines" actions. They go to the local daemon through MachinesController.
struct MachineActions {
    let link: ActionLink
    var modeSwitch = ModeSwitch()

    static let machine = ("string", "The machine name.")
    static let session = ("string", "The session id from machine.sessions.")

    var specs: [ActionSpec] {
        [
            ActionSpec(id: "machine.list", title: "Machines", help: "Lists the machines of the group: name, role (home or worker), last seen, version and live sessions.", kind: .read) { _ in
                await MainActor.run {
                    let s = MachinesController.shared.snapshot
                    guard let g = s.group else {
                        return .ok(summary: s.info.map { "Only this Mac (\($0.machine)) runs a daemon. It is in no group." } ?? "No daemon answers on this Mac.")
                    }
                    // The role of a member: home, or worker when it is another member.
                    let rows: [JSONValue] = g.members.map { m in
                        var o: [String: JSONValue] = ["machine": .string(m.machine.rawValue), "home": .bool(m.machine == g.home),
                                                      "role": .string(m.machine == g.home ? "home" : "worker"),
                                                      "sessions": .int(s.sessions[m.machine.rawValue]?.count ?? 0)]
                        if let v = m.version { o["version"] = .string(v) }
                        if let t = m.lastSeen { o["lastSeen"] = .string(isoFmt.string(from: t)) }
                        return .object(o)
                    }
                    return .ok(summary: "\(g.members.count) machine\(g.members.count == 1 ? "" : "s") in \(g.name).", data: .array(rows))
                }
            },
            remote("machine.sessions", "Machine sessions", "Lists the agent sessions on a machine of the group: id, agent, repo, branch, state and the last message.", .read),
            remote("session.read", "Read session", "Reads an agent session on a machine of the group: its state, prompt, last message and the last screen lines.",
                   .read, ["session": Self.session, "lines": ("integer", "Screen lines, at most 200. Default 40.")], required: ["session"]),
            remote("session.ask", "Ask session", "Types the text into an agent session on a machine of the group and waits for the reply. With `readOnly` (default), the agent gets the rule to answer only and change no files.",
                   .outward, ["session": Self.session, "text": ("string", "The question."), "timeoutSec": ("integer", "10 to 600. Default 180."),
                              "readOnly": ("boolean", "Default true.")], required: ["session", "text"]),
            remote("order.start", "Start on machine", "Starts an agent session for the item on another machine of the group. `repo` is the repo path on that machine.",
                   .outward, ["key": ItemActions.key, "repo": ("string", "The repo path on the machine."), "agent": ("string", "The agent name. Empty: the project default."),
                              "prompt": ("string", "Empty: the project prompt of the item.")], required: ["key", "repo"]),
            remote("order.get", "Order state", "Reads the state and the result of a work order on a machine of the group.",
                   .read, ["id": ("string", "The order id.")], required: ["id"]),
            remote("question.answerRemote", "Answer on machine", "Answers an agent question on a machine of the group. `answers` maps each question item id to an option label, a list of labels, or text.",
                   .change, ["id": ("string", "The question id."), "answers": ("object", "Item id → label, labels or text."), "note": ("string", "A note for the agent.")],
                   required: ["id", "answers"]),
            ActionSpec(id: "machine.mode", title: "Mode", help: "Sets the mode of this Mac, Full or Client, and restarts OverSire. A client shows the data of the home Mac.",
                       kind: .settings, input: ActionSpec.args(["mode": ("string", "full or client.")], required: ["mode"])) { a in
                await modeSwitch.run(a)
            },
            call("machine.installHooks", "Install hooks", "Installs the session hooks of agent CLIs on this Mac.",
                 ["harnesses": ("array", "Agent CLI names, for example claude and codex.")], required: ["harnesses"]) { a, c in
                _ = try await c.hooks(install: a.list("harnesses")); return nil
            },
            call("machine.remove", "Remove machine", "Removes a machine from the group. Its credential stops.", ["machine": Self.machine], required: ["machine"]) { a, c in
                try await c.remove(a.string("machine") ?? ""); return nil
            },
            call("machine.setHome", "Make home", "Makes a machine the home of the group store.", ["machine": Self.machine], required: ["machine"]) { a, c in
                try await c.setHome(a.string("machine") ?? "").warning
            },
        ]
    }

    /// An action on the daemon of one machine. The home daemon runs it.
    private func remote(_ id: String, _ title: String, _ help: String, _ kind: ActionKind, _ props: [String: (String, String)] = [:], required: [String] = []) -> ActionSpec {
        var props = props
        props["machine"] = Self.machine
        return ActionSpec(id: id, title: title, help: help, kind: kind, input: ActionSpec.args(props, required: ["machine"] + required))
    }

    private func call(_ id: String, _ title: String, _ help: String, _ props: [String: (String, String)], required: [String],
                      _ op: @escaping (ActionArgs, DaemonClient) async throws -> String?) -> ActionSpec {
        ActionSpec(id: id, title: title, help: help, kind: .settings, input: ActionSpec.args(props, required: required)) { a in
            let failed = await MachinesController.shared.call(title) { try await op(a, $0) }
            return failed.map { .failed($0) } ?? .ok(summary: "\(title): done.")
        }
    }
}

extension ModeSwitch {
    /// Writes the mode and the event, then restarts. Only a user runs it. A client can always go back to Full.
    func run(_ a: ActionArgs) async -> ActionResult {
        guard a.caller == .user else { return .notAllowed("Only you can change the mode of this Mac.") }
        guard let to = a.string("mode").flatMap(AppMode.init(rawValue:)) else { return .notAllowed("The mode is full or client.") }
        let k = await MainActor.run { state() }
        guard to != k.mode else { return .ok(summary: "This Mac is in \(to.rawValue) mode already.") }
        if to == .client, let why = k.reason { return .notAllowed(why) }
        let home = to == .client ? k.home : nil
        let payload: [String: JSONValue] = home.map { ["mode": .string(to.rawValue), "home": .string($0)] } ?? ["mode": .string(to.rawValue)]
        let text = home.map { "Mode set to Client of \($0)" } ?? "Mode set to Full"
        await MainActor.run {
            write(to)
            desk().action(.appModeChanged, item: nil, verb: "mode", text, payload: payload)
        }
        await settle()
        await MainActor.run { relaunch() }
        return .ok(summary: "\(text). OverSire restarts.")
    }
}
