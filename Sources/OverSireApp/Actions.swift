import Foundation
import OverSireCore

// ─── Action catalog ──────────────────────────────────────────────────────────
// Each button and each `oversire` command is one ActionSpec. An action shows no UI:
// a choice that a menu made is an arg. The app holds the specs (AppActionCatalog).

/// The risk of an action. Contract: actions.json ActionKind.
enum ActionKind: String, Codable, Sendable, CaseIterable {
    case read, change, outward, settings
}

/// Who runs an action.
enum ActionCaller: Hashable, Sendable {
    case user
    /// An `oversire` command. Nil agent: a human ran it.
    case cli(agent: String?)
    /// A click on a client app. The source app runs it for that Mac.
    case member(machine: String, name: String)
    /// An `oversire` command on another machine of the group. Nil agent: a human ran it.
    case remoteCLI(machine: String, agent: String?)

    /// The actor of the event rows of a change.
    var actor: EventActor {
        switch self {
        case .user, .cli(agent: nil): return .user
        case .cli(let agent?): return EventActor(type: .agent, name: agent)
        case .member(let machine, _): return EventActor(type: .human, name: nil, via: "app@\(machine)")
        case .remoteCLI(let machine, let agent): return EventActor(type: agent == nil ? .human : .agent, name: agent, via: "cli@\(machine)")
        }
    }
}

struct ActionArgs: Sendable {
    var values: JSONValue
    var caller: ActionCaller

    init(_ values: JSONValue = .object([:]), caller: ActionCaller = .user) {
        self.values = values
        self.caller = caller
    }

    subscript(_ key: String) -> JSONValue? { values[key] }
    func string(_ key: String) -> String? { values[key]?.string }
    func int(_ key: String) -> Int? { values[key]?.int }
    func bool(_ key: String) -> Bool? { values[key]?.bool }
}

enum ActionResult: Sendable, Equatable {
    case ok(summary: String, data: JSONValue? = nil)
    case failed(String)
    /// The action does not apply here: no capability, the wrong state, a missing arg.
    case notAllowed(String)

    var summary: String {
        switch self {
        case .ok(let s, _), .failed(let s), .notAllowed(let s): return s
        }
    }
}

struct ActionSpec: Sendable {
    /// For example item.setStatus, pr.merge, queue.add.
    let id: String
    let title: String
    /// For the agent and for the ⌘K palette.
    let help: String
    let kind: ActionKind
    /// A JSON Schema object for the args.
    let input: JSONValue
    /// The action hides when no provider has the capability.
    let capability: Capability?
    /// The body of the action. Nil: the daemon runs it.
    let perform: (@Sendable (ActionArgs) async -> ActionResult)?

    init(id: String, title: String, help: String, kind: ActionKind, input: JSONValue = ActionSpec.noArgs,
         capability: Capability? = nil, perform: (@Sendable (ActionArgs) async -> ActionResult)? = nil) {
        self.id = id
        self.title = title
        self.help = help
        self.kind = kind
        self.input = input
        self.capability = capability
        self.perform = perform
    }

    static let noArgs: JSONValue = .object(["type": .string("object"), "properties": .object([:])])

    /// A schema object with `properties` as name → (type, help). An array holds strings. `required` lists the names that must be set.
    static func args(_ properties: [String: (String, String)], required: [String] = []) -> JSONValue {
        var props: [String: JSONValue] = [:]
        for (name, p) in properties {
            var o: [String: JSONValue] = ["type": .string(p.0), "description": .string(p.1)]
            if p.0 == "array" { o["items"] = .object(["type": .string("string")]) }
            props[name] = .object(o)
        }
        var schema: [String: JSONValue] = ["type": .string("object"), "properties": .object(props)]
        if !required.isEmpty { schema["required"] = .array(required.sorted().map(JSONValue.string)) }
        return .object(schema)
    }
}

protocol ActionCatalog: Sendable {
    /// The actions that apply now.
    func specs() async -> [ActionSpec]
    /// The entry of `id`, also when no provider has its capability.
    func spec(_ id: String) -> ActionSpec?
    func run(_ id: String, _ args: ActionArgs) async -> ActionResult
}

extension ActionCatalog {
    func run(_ id: String, _ args: ActionArgs) async -> ActionResult {
        guard let perform = spec(id)?.perform else { return .notAllowed("No action \(id).") }
        return await perform(args)
    }

    /// Runs a call that came in a frame. The app never sends it on, so the action needs a body here.
    func runFrame(_ id: String, _ args: ActionArgs) async -> ActionResult {
        guard spec(id)?.perform != nil else { return .notAllowed("Update the OverSire daemon: run oversire update.") }
        return await run(id, args)
    }
}

/// A fixed list of actions.
struct ActionList: ActionCatalog {
    let all: [ActionSpec]

    init(_ all: [ActionSpec]) { self.all = all }

    func specs() async -> [ActionSpec] { all }
    func spec(_ id: String) -> ActionSpec? { all.first { $0.id == id } }
}
