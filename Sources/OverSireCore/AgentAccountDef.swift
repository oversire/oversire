import Foundation

// ─── Defined agent accounts ──────────────────────────────────────────────────
// A defined account says how a harness logs in and where its calls go. Home keeps it in the store
// collection agent-accounts. An agent (AgentDef.account) uses one. The JSON form is in
// Contract/schema/store.json (AgentAccountDef), agent-account.json and agents.json.
// Not AgentAccount: that is the observed account with its plan limits.

/// Where the calls of an account go. Open set.
public struct AgentProvider: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let anthropic: AgentProvider = "anthropic"
    public static let bedrock: AgentProvider = "bedrock"
    public static let vertex: AgentProvider = "vertex"
    public static let openrouter: AgentProvider = "openrouter"
    public static let zai: AgentProvider = "zai"
    public static let openai: AgentProvider = "openai"
    public static let custom: AgentProvider = "custom"

    /// The base URL and the name that the editor offers for a provider.
    public static let presets: [AgentProvider: (baseUrl: String?, label: String)] = [
        .anthropic: (nil, "Anthropic"),
        .bedrock: (nil, "Amazon Bedrock"),
        .vertex: (nil, "Google Vertex AI"),
        .openrouter: ("https://openrouter.ai/api", "OpenRouter"),
        .zai: ("https://api.z.ai/api/anthropic", "Z.ai"),
        .openai: (nil, "OpenAI"),
        .custom: (nil, "Custom"),
    ]
}

/// How the harness logs in with a defined account. Open set. Not AgentLogin: oauth here is the observed login token.
public struct AgentAccountLogin: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// The login of each Mac. No secret.
    public static let subscription: AgentAccountLogin = "subscription"
    public static let oauth: AgentAccountLogin = "oauth"
    public static let apiKey: AgentAccountLogin = "api_key"
}

/// One problem of an account. The text never holds a secret.
public enum AgentAccountProblem: Error, Hashable, Sendable, CustomStringConvertible {
    case badID
    case harnessMismatch(harness: String)
    case badLabel
    case noSecretKey
    case secretKeyOnSubscription
    case badSecretKey
    case badBaseURL
    case badModelAlias(String)
    case emptyModel(String)
    case tooManyEnv
    case env(EnvProblem)
    case setByAccount(String)
    case reservedName

    public var description: String {
        switch self {
        case .badID: "The id is <harness>:<name>, for example claude:btd. The name has a–z, 0–9 and -."
        case .harnessMismatch(let h): "The harness must be \(h), the part of the id before the colon."
        case .badLabel: "The label has 1 to \(AgentAccountDef.maxLabel) characters."
        case .noSecretKey: "Name the env key of the secret."
        case .secretKeyOnSubscription: "A subscription login has no secret key."
        case .badSecretKey: "The secret key is not a valid env name, or OverSire reserves it."
        case .badBaseURL: "The base URL is https, or http to localhost or a .lan host. It has no user, query or fragment."
        case .badModelAlias(let a): "Unknown model alias \(a). Use \(AgentAccountDef.modelAliases.joined(separator: ", "))."
        case .emptyModel(let a): "The model of \(a) has 1 to 200 characters."
        case .tooManyEnv: "An account has at most \(AgentAccountDef.maxEnv) env rows."
        case .env(let p): p.description
        case .setByAccount(let k): "The account sets \(k) already. Remove the env row."
        case .reservedName: "The name \(AgentAccountDef.loginName) is for the usage with no account. Use another name."
        }
    }
}

/// One env row that the daemon sets for a session of the account. A secret row has no value.
public struct AgentEnvPreview: Codable, Hashable, Sendable {
    /// account: the base URL and the env rows. provider: the switch and the region of bedrock and vertex.
    /// models: the model map. login: the secret key.
    public enum Source: String, Codable, Hashable, Sendable { case account, provider, models, login }

    public var key: String
    public var value: String?
    public var secret: Bool
    public var from: Source

    public init(key: String, value: String? = nil, secret: Bool = false, from: Source) {
        self.key = key
        self.value = secret ? nil : value
        self.secret = secret
        self.from = from
    }
}

/// A defined account in the home store (collection agent-accounts). The id is `<harness>:<name>`.
public struct AgentAccountDef: StoreRecord {
    public static let collection = "agent-accounts"
    public static let maxLabel = 80
    public static let maxEnv = 32
    /// The model aliases, in the order of the env preview.
    public static let modelAliases = ["default", "opus", "sonnet", "haiku", "small"]

    public var id: String
    public var label: String?                 // nil: the harness and the name
    public var harness: String                // an AgentBinder Harness raw value
    public var provider: AgentProvider
    public var login: AgentAccountLogin
    public var secretKey: String?             // the env key of the secret; nil for a subscription
    public var baseUrl: String?
    public var region: String?                // bedrock and vertex
    public var models: [String: String]?      // alias to model id
    public var env: [EnvVar]
    public var machines: [String]?            // nil: all machines of the group
    public var importedFrom: String?          // the script name, never the path
    public var updatedAt: Date
    public var updatedBy: String?

    public init(id: String, label: String? = nil, harness: String, provider: AgentProvider, login: AgentAccountLogin,
                secretKey: String? = nil, baseUrl: String? = nil, region: String? = nil, models: [String: String]? = nil,
                env: [EnvVar] = [], machines: [String]? = nil, importedFrom: String? = nil, updatedAt: Date = Date(),
                updatedBy: String? = nil) {
        self.id = id
        self.label = label
        self.harness = harness
        self.provider = provider
        self.login = login
        self.secretKey = secretKey
        self.baseUrl = baseUrl
        self.region = region
        self.models = models
        self.env = env
        self.machines = machines
        self.importedFrom = importedFrom
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
    }

    public static func validID(_ s: String) -> Bool {
        s.wholeMatch(of: /[a-z][a-z0-9-]{0,31}:[a-z0-9][a-z0-9-]{0,47}/) != nil
    }

    /// The reserved name of the Mac login row of the prices: the usage with no defined account.
    public static let loginName = "login"

    /// "claude:login": the id of the Mac login row of a harness.
    public static func loginID(harness: String) -> String { harness + ":" + loginName }

    /// The harness of a Mac login id, else nil.
    public static func loginHarness(_ id: String) -> String? {
        guard validID(id), id.hasSuffix(":" + loginName) else { return nil }
        return String(id.dropLast(loginName.count + 1))
    }

    /// The name: the part of the id after the colon.
    public var name: String { id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? id }

    /// The label, else the harness and the name, for example "Claude · Btd".
    public var displayLabel: String {
        if let l = label, !l.isEmpty { return l }
        let cap = { (s: String) in s.prefix(1).uppercased() + s.dropFirst() }
        return "\(cap(harness)) · \(cap(name))"
    }

    public func usable(on machine: String) -> Bool { machines.map { $0.contains(machine) } ?? true }

    /// The same account, without the edit stamp.
    public func sameDefinition(as o: AgentAccountDef) -> Bool {
        var a = self, b = o
        a.updatedAt = .distantPast; a.updatedBy = nil
        b.updatedAt = .distantPast; b.updatedBy = nil
        return a == b
    }

    /// The rows that the account sets, with no row of the env list.
    func derivedRows() -> [AgentEnvPreview] {
        var rows: [AgentEnvPreview] = []
        func plain(_ k: String, _ v: String, _ from: AgentEnvPreview.Source) { rows.append(AgentEnvPreview(key: k, value: v, from: from)) }
        switch harness {
        case "claude":
            if provider == .bedrock {
                plain("CLAUDE_CODE_USE_BEDROCK", "1", .provider)
                if let r = region { plain("AWS_REGION", r, .provider) }
            } else if provider == .vertex {
                plain("CLAUDE_CODE_USE_VERTEX", "1", .provider)
                if let r = region { plain("CLOUD_ML_REGION", r, .provider) }
            }
            if let u = baseUrl { plain("ANTHROPIC_BASE_URL", u, .account) }
            let keys = ["default": "ANTHROPIC_MODEL", "opus": "ANTHROPIC_DEFAULT_OPUS_MODEL", "sonnet": "ANTHROPIC_DEFAULT_SONNET_MODEL",
                        "haiku": "ANTHROPIC_DEFAULT_HAIKU_MODEL", "small": "ANTHROPIC_SMALL_FAST_MODEL"]
            for alias in Self.modelAliases {
                if let m = models?[alias], let k = keys[alias] { plain(k, m, .models) }
            }
        case "codex":
            if let u = baseUrl { plain("OPENAI_BASE_URL", u, .account) }
        default:
            break
        }
        if login != .subscription, let k = secretKey { rows.append(AgentEnvPreview(key: k, secret: true, from: .login)) }
        return rows
    }

    /// The env that the daemon sets for a session, in this order: provider, base URL, models, secret key, env rows.
    /// A later row of the same key replaces an earlier row. A secret row has no value.
    public func envPreview() -> [AgentEnvPreview] {
        var rows = derivedRows()
        for v in env {
            rows.removeAll { $0.key == v.key }
            rows.append(AgentEnvPreview(key: v.key, value: v.value, secret: v.secret, from: .account))
        }
        return rows
    }

    public func problems() -> [AgentAccountProblem] {
        var out: [AgentAccountProblem] = []
        if !Self.validID(id) {
            out.append(.badID)
        } else if let h = id.split(separator: ":").first, String(h) != harness {
            out.append(.harnessMismatch(harness: String(h)))
        }
        if Self.loginHarness(id) != nil { out.append(.reservedName) }
        if let l = label, l.isEmpty || l.count > Self.maxLabel { out.append(.badLabel) }
        if login == .subscription {
            if secretKey != nil { out.append(.secretKeyOnSubscription) }
        } else if let k = secretKey {
            if !AgentEnv.validKey(k) || AgentEnv.reserved(k) { out.append(.badSecretKey) }
        } else {
            out.append(.noSecretKey)
        }
        if let u = baseUrl, !Self.validBaseURL(u) { out.append(.badBaseURL) }
        for (alias, m) in (models ?? [:]).sorted(by: { $0.key < $1.key }) {
            if !Self.modelAliases.contains(alias) { out.append(.badModelAlias(alias)) }
            else if m.isEmpty || m.count > 200 { out.append(.emptyModel(alias)) }
        }
        if env.count > Self.maxEnv { out.append(.tooManyEnv) }
        out += AgentEnv.errors(env).filter { $0 != .tooMany }.map(AgentAccountProblem.env)
        let set = Set(derivedRows().map(\.key))
        for v in env where set.contains(v.key) { out.append(.setByAccount(v.key)) }
        return out
    }

    /// https, or http to localhost or a .lan host. No user, query or fragment.
    public static func validBaseURL(_ s: String) -> Bool {
        guard s.count <= 500, !s.contains(where: { $0.isWhitespace || "?#@".contains($0) }),
              let c = URLComponents(string: s), let host = c.host, !host.isEmpty else { return false }
        switch c.scheme {
        case "https": return true
        case "http": return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]" || host.hasSuffix(".lan")
        default: return false
        }
    }
}

/// One defined account with what home knows about it. secrets holds keys, never values.
public struct AgentAccountView: Codable, Hashable, Sendable {
    public var def: AgentAccountDef
    public var agents: [String]
    public var secrets: [AgentSecretKey]
    /// The ids of the observed accounts (limits) that link to this account.
    public var observed: [AgentAccountID]
    public var env: [AgentEnvPreview]

    public init(def: AgentAccountDef, agents: [String] = [], secrets: [AgentSecretKey] = [], observed: [AgentAccountID] = [],
                env: [AgentEnvPreview] = []) {
        self.def = def
        self.agents = agents
        self.secrets = secrets
        self.observed = observed
        self.env = env
    }
}

/// The body of POST /v1/agent-accounts/{id}/check.
public struct AgentAccountCheckRequest: Codable, Hashable, Sendable {
    public var machine: MachineName?
    public init(machine: MachineName? = nil) { self.machine = machine }
}

/// The answer of the check: the daemon reads the account with the env of the defined account.
public struct AgentAccountCheck: Codable, Hashable, Sendable {
    public var account: String
    public var machine: MachineName
    public var ok: Bool
    public var observed: AgentAccount?
    public var error: AgentAccountError?
    public var at: Date

    public init(account: String, machine: MachineName, ok: Bool, observed: AgentAccount? = nil, error: AgentAccountError? = nil, at: Date) {
        self.account = account
        self.machine = machine
        self.ok = ok
        self.observed = observed
        self.error = error
        self.at = at
    }
}

/// The body of POST /v1/agent-accounts/import.
public struct AgentAccountImportRequest: Codable, Hashable, Sendable {
    public var from: [String]?
    public var dryRun: Bool
    public var agents: Bool?
    public var names: [String: String]?
    public var agentNames: [String: String]?

    public init(from: [String]? = nil, dryRun: Bool, agents: Bool? = nil, names: [String: String]? = nil,
                agentNames: [String: String]? = nil) {
        self.from = from
        self.dryRun = dryRun
        self.agents = agents
        self.names = names
        self.agentNames = agentNames
    }
}

/// One wrapper script and what the import makes of it. It holds env keys, never a value.
public struct ImportScript: Codable, Hashable, Sendable {
    public var script: String
    public var path: String
    public var account: String
    public var provider: AgentProvider
    public var login: AgentAccountLogin
    public var secretKey: String?
    public var baseUrl: String?
    public var models: [String: String]?
    public var envKeys: [String]
    public var secretEnvKeys: [String]
    public var agent: String?
    public var usedBy: [String]
    public var skipped: String?
    public var exists: Bool

    public init(script: String, path: String, account: String, provider: AgentProvider, login: AgentAccountLogin,
                secretKey: String? = nil, baseUrl: String? = nil, models: [String: String]? = nil, envKeys: [String] = [],
                secretEnvKeys: [String] = [], agent: String? = nil, usedBy: [String] = [], skipped: String? = nil, exists: Bool = false) {
        self.script = script
        self.path = path
        self.account = account
        self.provider = provider
        self.login = login
        self.secretKey = secretKey
        self.baseUrl = baseUrl
        self.models = models
        self.envKeys = envKeys
        self.secretEnvKeys = secretEnvKeys
        self.agent = agent
        self.usedBy = usedBy
        self.skipped = skipped
        self.exists = exists
    }
}

public struct AgentAccountImportPlan: Codable, Hashable, Sendable {
    public var scripts: [ImportScript]
    public init(scripts: [ImportScript]) { self.scripts = scripts }
}

/// The answer of POST /v1/agent-accounts/import. secrets: scope/agent/KEY, never a value.
public struct AgentAccountImportResult: Codable, Hashable, Sendable {
    public struct Failure: Codable, Hashable, Sendable {
        public var script: String
        public var error: String
        public init(script: String, error: String) {
            self.script = script
            self.error = error
        }
    }

    public var plan: AgentAccountImportPlan
    public var accounts: [String]
    public var agents: [String]
    public var secrets: [String]
    public var failed: [Failure]

    public init(plan: AgentAccountImportPlan, accounts: [String] = [], agents: [String] = [], secrets: [String] = [],
                failed: [Failure] = []) {
        self.plan = plan
        self.accounts = accounts
        self.agents = agents
        self.secrets = secrets
        self.failed = failed
    }
}

/// One agent with its start command and its users (agents.json).
public struct AgentView: Codable, Hashable, Sendable {
    public var def: AgentDef
    /// The saved command, else the derived command.
    public var command: String
    public var accountLabel: String?
    /// The start keys of the live sessions that run the agent.
    public var usedBy: [String]

    public init(def: AgentDef, command: String, accountLabel: String? = nil, usedBy: [String] = []) {
        self.def = def
        self.command = command
        self.accountLabel = accountLabel
        self.usedBy = usedBy
    }
}

/// The answer of GET /v1/agents.
public struct AgentList: Codable, Hashable, Sendable {
    public var agents: [AgentView]
    public init(agents: [AgentView]) { self.agents = agents }
}

/// The body of POST /v1/agents/{name}/test.
public struct AgentTestRequest: Codable, Hashable, Sendable {
    public var machine: MachineName?
    public var prompt: String?

    public init(machine: MachineName? = nil, prompt: String? = nil) {
        self.machine = machine
        self.prompt = prompt
    }
}

/// The answer of the agent test: one short turn with the account env.
public struct AgentTestResult: Codable, Hashable, Sendable {
    public var agent: String
    public var account: String?
    public var machine: MachineName
    public var ok: Bool
    public var model: String?
    public var observed: AgentAccountID?
    public var text: String?
    public var ms: Int
    public var error: String?

    public init(agent: String, account: String? = nil, machine: MachineName, ok: Bool, model: String? = nil,
                observed: AgentAccountID? = nil, text: String? = nil, ms: Int, error: String? = nil) {
        self.agent = agent
        self.account = account
        self.machine = machine
        self.ok = ok
        self.model = model
        self.observed = observed
        self.text = text
        self.ms = ms
        self.error = error
    }
}
