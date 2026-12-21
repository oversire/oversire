import Foundation
import OverSireCore

// ─── New session start ───────────────────────────────────────────────────────
// Intake on: an intake item with the files, then a terminal with a prompt that names the item.
// Intake off: the files go to the sessions machine, then a terminal with a prompt that lists their paths.
// Intake and Item modes: only the item and its files. No terminal.

enum SessionStartError: LocalizedError, Equatable {
    case noProject(String)
    case noRoot(String)
    case noRuntime
    case noIntake(String)
    case noCreate(String)
    case badCommand(String)
    case hostFiles(String)
    case noRunbooks
    case runsOn(String)

    var errorDescription: String? {
        switch self {
        case .noProject(let k): return "OverSire does not track the project \(k)."
        case .noRoot(let k): return "Choose an Orca workspace folder for \(k) first."
        case .noRuntime: return "No OverSire daemon runs on the sessions machine. See Settings › Machines."
        case .noIntake(let k): return "The tracker of \(k) cannot make intake items with files."
        case .noCreate(let k): return "The tracker of \(k) cannot take files."
        case .badCommand(let e): return "The agent command is not valid: \(e)"
        case .hostFiles(let e): return "The files did not go to the sessions machine: \(e)"
        case .noRunbooks: return "The daemon on the sessions machine cannot run runbooks. Update oversire."
        case .runsOn(let why): return why
        }
    }
}

/// The first message of the agent. A placeholder in the user text stays as it is.
enum SessionPrompt {
    /// Plan on an intake item (OVERSIRE-373): accept it first, then the plan steps.
    static let intakeDefault = """
        {text}

        This request is intake item {key}. It is not a ticket yet. Plan it. Do not implement it.
        First accept the intake item, so that it becomes a real work item with the same ID ({key}):
          oversire intake accept {key}
        Do not make a new ticket.
        Its files: oversire vendor run --project {project} -- wi attachment download {item} --dir .oversire/{key}
        """ + "\n\n" + planSteps
    /// Plan on a work item (OVERSIRE-373, was Refine in OVERSIRE-310).
    static let refineDefault = """
        {text}

        This is work item {key}. Plan it. Do not implement it.
        Its files: oversire vendor run --project {project} -- wi attachment download {item} --dir .oversire/{key}
        """ + "\n\n" + planSteps
    /// The steps of each Plan session. The plan ends at the plan review in Work › Review.
    static let planSteps = """
        Ask the user questions when a decision is theirs.
        Write the plan to .oversire/plans/{key}.md. Start each part with a ## heading:
        logic flow, files and interfaces, test plan, order.
        Replace the description of {key} with the refined details:
          oversire item edit {key} --body-file <file>
        Do not edit the OverSire block in the description.
        For a sizeable item, add sub-items in a sensible order, each with the same detail,
        and set the "blocked by" relations. Post the plan as a comment on {key}.
        Then hand off the plan for review, and stop:
          oversire review ready --key {key} --kind plan --plan .oversire/plans/{key}.md --note "<one line>"
        The review comes back to this session. Answer each comment, change the plan, and run the same command again.
        """
    /// The head of the first message of Plan N together (OVERSIRE-1088). `planTogether(keys:project:why:)` adds the steps of each item.
    /// It is not a setting.
    static let planTogether = """
        Plan {keys} together, in this order. {why}Do not write code. Ask me when a decision is mine.
        The items of {project}, in the order of the plan:
        {list}
        The items share decisions. Settle each decision once, for all the items.
        Write one plan for each item to .oversire/plans/<KEY>.md, in this order. Start each part with a ## heading:
        logic flow, files and interfaces, test plan, order.
        For each item, in this order:
        """
    /// The intake default of OVERSIRE-373 to OVERSIRE-574, with `plane-cli`. A saved copy of it moves to `intakeDefault`.
    static let intakePlaneCLI = """
        {text}

        This request is intake item {key}. It is not a ticket yet. Plan it. Do not implement it.
        First accept the intake item, so that it becomes a real work item with the same ID ({key}):
          plane-cli intake update {intake} -w {workspace} -p {project} --status 1
        Do not make a new ticket.
        Its files: plane-cli wi attachment download {item} -w {workspace} -p {project} --dir .oversire/{key}
        """ + "\n\n" + planStepsPlaneCLI
    /// The Plan default of OVERSIRE-373 to OVERSIRE-574, with `plane-cli`. A saved copy of it moves to `refineDefault`.
    static let refinePlaneCLI = """
        {text}

        This is work item {key}. Plan it. Do not implement it.
        Its files: plane-cli wi attachment download {item} -w {workspace} -p {project} --dir .oversire/{key}
        """ + "\n\n" + planStepsPlaneCLI
    static let planStepsPlaneCLI = """
        Ask the user questions when a decision is theirs.
        Write the plan to .oversire/plans/{key}.md. Start each part with a ## heading:
        logic flow, files and interfaces, test plan, order.
        Replace the description of {key} with the refined details:
          plane-cli wi update {key} -w {workspace} -p {project} --description-md <file>
        Do not edit the OverSire block in the description.
        For a sizeable item, add sub-items in a sensible order, each with the same detail,
        and set the "blocked by" relations. Post the plan as a comment on {key}.
        Then hand off the plan for review, and stop:
          oversire review ready --key {key} --kind plan --plan .oversire/plans/{key}.md --note "<one line>"
        The review comes back to this session. Answer each comment, change the plan, and run the same command again.
        """
    /// The intake default of OVERSIRE-193 to OVERSIRE-372. A saved copy of it moves to `intakeDefault`.
    static let intakeRefine = """
        {text}

        This request is intake item {key}. It is not a ticket yet.
        Do not implement it. Refine the details with the user:
        ask questions, and give a preview or a plan.
        When the user approves, accept the intake item, so that it
        becomes a real work item with the same ID ({key}):
          plane-cli intake update {intake} -w {workspace} -p {project} --status 1
        Then replace its description with the refined details
        (--description-md), and add sub-items if the work needs them.
        Do not make a new ticket.
        Its files: plane-cli wi attachment download {item} -w {workspace} -p {project} --dir .oversire/{key}
        """
    /// The default before OVERSIRE-193. A saved copy of it moves to `intakeDefault`.
    static let intakeOld = """
        {text}

        This request is intake item {key}.
        Its files: plane-cli wi attachment download {item} -w {workspace} -p {project} --dir .oversire/{key}
        """
    /// The Refine default of OVERSIRE-310. A saved copy of it moves to `refineDefault`.
    static let refineOld = """
        {text}

        This is work item {key}. Do not implement it.
        Refine the details with the user:
        ask questions, and give a preview or a plan.
        When the user approves, replace its description with the refined details
          plane-cli wi update {key} -w {workspace} -p {project} --description-md <file>
        and add sub-items if the work needs them. Do not make a new ticket.
        Do not edit the OverSire block in the description.
        Its files: plane-cli wi attachment download {item} -w {workspace} -p {project} --dir .oversire/{key}
        """

    /// An edited template stays. An old default becomes the new one.
    static func migrate(intake t: String) -> String { [intakeOld, intakeRefine, intakePlaneCLI].contains(t) ? intakeDefault : t }
    static func migrate(refine t: String) -> String { t == refineOld || t == refinePlaneCLI ? refineDefault : t }
    static let filesDefault = "{text}\n\nAttached files:\n{paths}"
    /// The last paragraph of each item start. A Done parent with open sub-items is not finished (OVERSIRE-205).
    static let subItemsRule = "When you set the parent to Done, set each finished sub-item to Done too. "
        + "Leave a sub-item open only when it is not done, and say why in a comment."

    static func withSubItemsRule(_ prompt: String) -> String {
        prompt.contains(subItemsRule) ? prompt : prompt + "\n\n" + subItemsRule
    }

    /// With no files, the template lines that hold {item} drop.
    static func intake(_ template: String, values: [String: String], files: Bool) -> String {
        let t = files ? template : template.components(separatedBy: "\n").filter { !$0.contains("{item}") }.joined(separator: "\n")
        return resolve(t, values).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func files(_ template: String, text: String, paths: [String]) -> String {
        resolve(template, ["text": text, "paths": paths.joined(separator: "\n")]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One pass, so that a value is never read as a template.
    static func resolve(_ template: String, _ values: [String: String]) -> String {
        let re = try! NSRegularExpression(pattern: "\\{([a-zA-Z]+)\\}")
        let ns = template as NSString
        var out = "", at = 0
        for m in re.matches(in: template, range: NSRange(location: 0, length: ns.length)) {
            guard let v = values[ns.substring(with: m.range(at: 1))] else { continue }
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at)) + v
            at = m.range.location + m.range.length
        }
        return out + ns.substring(from: at)
    }

    /// The first message of Plan N together (OVERSIRE-1088): the keys, the items, then the plan steps of each item.
    /// `why` is one sentence before "Do not write code", or nil.
    static func planTogether(keys: [(key: String, title: String, url: String)], project: String, why: String?) -> String {
        let list = keys.map { "  \($0.key): \($0.title) \($0.url)" }.joined(separator: "\n")
        let head = resolve(planTogether, ["keys": and(keys.map(\.key)), "list": list, "project": project, "why": why.map { $0 + " " } ?? ""])
        return head + "\n" + keys.map { planTogetherSteps($0.key) }.joined(separator: "\n")
            + "\nStop when each plan is handed off. The review of each item comes back to this session. "
            + "Answer each comment, change the plan, and run the same command again.\n"
    }

    /// The plan steps of one item of Plan N together: `planSteps` with the key of the item.
    static func planTogetherSteps(_ key: String) -> String {
        """
        \(key):
          Replace the description of \(key) with the refined details:
            oversire item edit \(key) --body-file <file>
          Do not edit the OverSire block in the description.
          For a sizeable item, add sub-items in a sensible order, each with the same detail,
          and set the "blocked by" relations. Post the plan as a comment on \(key).
          Then hand off the plan for review:
            oversire review ready --key \(key) --kind plan --plan .oversire/plans/\(key).md --note "<one line>"
        """
    }

    /// "CAR-165, CAR-166, CAR-167 and CAR-168".
    static func and(_ words: [String]) -> String {
        guard words.count > 1 else { return words.first ?? "" }
        return words.dropLast().joined(separator: ", ") + " and " + words[words.count - 1]
    }
}

final class SessionStarter {
    struct Request {
        var project: String          // ProjectRef.storeKey
        var text: String
        var files: [NewSessionModel.Attachment]
        var intake: Bool
        var title: String? = nil
        var state: String? = nil
        var priority: String? = nil
        var agent: String? = nil     // nil: the default agent
    }

    /// The item of the Intake and Item modes.
    struct Made: Equatable {
        var item: ItemRef
        var missing: [String]

        func detail(files: Int) -> String {
            let n = "\(files) file\(files == 1 ? "" : "s")"
            if !missing.isEmpty { return "\(missing.count) of \(n) did not upload: \(missing.joined(separator: ", "))." }
            return files == 0 ? "No session started." : "It holds \(n). No session started."
        }
    }

    struct Result: Equatable {
        var session: SessionRef
        var item: ItemRef?
        var paths: [String]          // the host paths of the direct route
        var missing: [String]        // the files that did not upload after the retries
        var terminal: String         // the terminal title

        /// The last line of the toast.
        func detail(files: Int) -> String {
            let n = "\(files) file\(files == 1 ? "" : "s")"
            if let i = item {
                if !missing.isEmpty { return "\(missing.count) of \(n) did not upload to \(i.key): \(missing.joined(separator: ", "))." }
                return files == 0 ? "Intake \(i.key) tracks this work. The prompt names it." : "Intake \(i.key) holds \(n). The prompt names it."
            }
            return paths.isEmpty ? "The prompt went as typed." : "\(n) copied to the sessions machine. The prompt has their paths."
        }
    }

    private let project: (String) -> ProjectRef?
    private let filing: ItemFiling
    private let terminal: () -> AgentTerminal?
    private let hostFiles: () -> (any HostFileWriting)?
    private let root: (String) -> String?
    private let uploader: AttachmentUploader

    init(project: @escaping (String) -> ProjectRef?,
         filing: ItemFiling,
         terminal: @escaping () -> AgentTerminal?,
         hostFiles: @escaping () -> (any HostFileWriting)?,
         root: @escaping (String) -> String?,
         uploader: AttachmentUploader = AttachmentUploader()) {
        self.project = project
        self.filing = filing
        self.terminal = terminal
        self.hostFiles = hostFiles
        self.root = root
        self.uploader = uploader
    }

    /// False when the project has its intake off. Nil when the tracker does not tell.
    func intakeOn(_ store: String) async -> Bool? {
        guard let p = project(store) else { return nil }
        return await filing.intakeOn(p)
    }

    func enableIntake(_ store: String) async throws {
        guard let p = project(store) else { throw ProviderError.notFound }
        try await filing.enableIntake(p)
    }

    /// Makes an intake item (`intake`) or a work item, then sends the files to it. No terminal opens.
    func create(_ r: Request, intake: Bool, progress: @escaping (String) -> Void) async throws -> Made {
        guard let p = project(r.project) else { throw SessionStartError.noProject(r.project) }
        let key = p.key ?? r.project
        let draft = ItemDraft(title: r.title ?? NewSessionModel.title(r.text), bodyMarkdown: r.text,
                              status: intake ? nil : r.state, priority: intake || r.priority == "none" ? nil : r.priority)
        let files = r.files.map { AttachmentUpload(name: $0.name, mimeType: $0.mimeType, data: $0.data) }
        if !files.isEmpty && !filing.can(p, .attachments) { throw SessionStartError.noCreate(key) }
        let item: ItemRef
        if intake {
            guard filing.can(p, .intakeCreate) else { throw SessionStartError.noIntake(key) }
            progress("Creating intake…")
            item = try await filing.createIntake(draft, p).item
        } else {
            progress("Creating item…")
            item = try await filing.create(draft, p)
        }
        var missing: [String] = []
        if !files.isEmpty {
            progress("Sending \(files.count) file\(files.count == 1 ? "" : "s")…")
            missing = await uploader.upload(files, to: item) { [filing] in try await filing.attach($0, item) }
        }
        return Made(item: item, missing: missing)
    }

    /// `progress` gets the label of each step. All checks come before the first change.
    func start(_ r: Request, progress: @escaping (String) -> Void) async throws -> Result {
        guard let p = project(r.project) else { throw SessionStartError.noProject(r.project) }
        let key = p.key ?? r.project
        guard let path = root(r.project), !path.isEmpty else { throw SessionStartError.noRoot(key) }
        guard let term = terminal() else { throw SessionStartError.noRuntime }
        let cfg = PROJECTS_CFG.runtime
        let agent = r.agent ?? PROJECTS_CFG.defaultAgent(key)
        // An agent kind of Orca starts itself (OVERSIRE-1077): the daemon builds its command.
        let name = NewSessionModel.termName(agent: OrcaAgentName.id(agent) ?? agent, text: r.text)
        let title = NewSessionModel.title(r.text)
        var launch = cfg.launch(agent, name: name, key: key, title: title)
        if let m = PROJECTS_CFG.projectModel(key, agent: agent) { launch.model = m }
        if OrcaAgentName.id(agent) == nil {
            do { launch.command = try cfg.command(for: agent).resolve(name: name, key: key, title: title) } catch {
                throw SessionStartError.badCommand(String(describing: error))
            }
        }
        var host: (any HostFileWriting)?
        if r.intake {
            guard filing.can(p, .intakeCreate), r.files.isEmpty || filing.can(p, .attachments) else { throw SessionStartError.noIntake(key) }
        } else if !r.files.isEmpty {
            guard let h = hostFiles(), h.capabilities.contains(.hostFiles) else { throw SessionStartError.hostFiles("the runtime cannot take files.") }
            host = h
        }

        var item: ItemRef?
        var paths: [String] = [], missing: [String] = []
        let prompt: String
        let count = "\(r.files.count) file\(r.files.count == 1 ? "" : "s")"
        if r.intake {
            progress("Creating item…")
            let made = try await filing.createIntake(ItemDraft(title: r.title ?? title, bodyMarkdown: r.text), p)
            item = made.item
            if !r.files.isEmpty {
                progress("Sending \(count)…")
                let files = r.files.map { AttachmentUpload(name: $0.name, mimeType: $0.mimeType, data: $0.data) }
                missing = await uploader.upload(files, to: made.item) { [filing] in try await filing.attach($0, made.item) }
            }
            prompt = SessionPrompt.intake(cfg.sessionIntakePrompt, values: [
                "text": r.text, "key": made.item.key, "item": made.item.id, "intake": made.intake.id,
                "workspace": p.account.id, "project": key,
            ], files: !r.files.isEmpty)
        } else if let h = host {
            progress("Sending \(count)…")
            do {
                paths = try await h.writeFiles(r.files.map { HostFile(name: $0.name, data: $0.data) }, workspacePath: path,
                                                      dir: "/tmp/oversire/" + UUID().uuidString.lowercased()) { _, _ in }
            } catch {
                throw SessionStartError.hostFiles((error as? ProviderError)?.message ?? error.localizedDescription)
            }
            prompt = SessionPrompt.files(cfg.sessionFilesPrompt, text: r.text, paths: paths)
        } else {
            prompt = r.text
        }
        progress("Opening terminal…")
        let s = try await term.openTerminal(path: path, title: name, launch: launch, prompt: prompt)
        try? await term.show(s)
        return Result(session: s, item: item, paths: paths, missing: missing, terminal: name)
    }
}
