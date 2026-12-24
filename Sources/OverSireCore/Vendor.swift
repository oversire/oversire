import Foundation

// The wire types of the app calls vendor.run, vendor.list, vendor.skill, vendor.install, vendor.remove and vendorAccount.* (app-call.json).

/// The args of vendor.run. Set `project` or `account`.
public struct VendorRunArgs: Codable, Hashable, Sendable {
    public var project: String?
    public var account: String?
    public var args: [String]
    public var cwd: String?

    public init(project: String? = nil, account: String? = nil, args: [String], cwd: String? = nil) {
        self.project = project
        self.account = account
        self.args = args
        self.cwd = cwd
    }
}

/// The data of a vendor.run result.
public struct VendorRunOutput: Codable, Hashable, Sendable {
    public var vendor: String
    public var account: String
    public var exit: Int
    public var stdout: String
    public var stderr: String
    public var truncated: Bool?
    public var timedOut: Bool?
    public var ms: Int

    public init(vendor: String, account: String, exit: Int, stdout: String, stderr: String,
                truncated: Bool? = nil, timedOut: Bool? = nil, ms: Int) {
        self.vendor = vendor
        self.account = account
        self.exit = exit
        self.stdout = stdout
        self.stderr = stderr
        self.truncated = truncated
        self.timedOut = timedOut
        self.ms = ms
    }
}

/// Where the binary comes from: the OverSire copy, or the PATH folders.
public enum VendorSource: String, Codable, Hashable, Sendable {
    case oversire, path
}

public enum VendorState: String, Codable, Hashable, Sendable {
    case ok, old, missing
}

/// One row of the data of vendor.list. `path` is the binary that vendor.run runs. No state: an app before OVERSIRE-580.
public struct VendorCLIRow: Codable, Hashable, Sendable {
    public var provider: String
    public var vendor: String
    public var binary: String
    public var path: String?
    public var version: String?
    public var minVersion: String?
    public var source: VendorSource?
    public var state: VendorState?
    public var accounts: [String]
    public var projects: [String]
    /// The version of the OverSire copy, also when the PATH copy wins.
    public var ownVersion: String?
    /// An install or a remove that runs now.
    public var job: VendorJob?

    public init(provider: String, vendor: String, binary: String, path: String? = nil, version: String? = nil,
                minVersion: String? = nil, source: VendorSource? = nil, state: VendorState? = nil,
                accounts: [String], projects: [String], ownVersion: String? = nil, job: VendorJob? = nil) {
        self.provider = provider
        self.vendor = vendor
        self.binary = binary
        self.path = path
        self.version = version
        self.minVersion = minVersion
        self.source = source
        self.state = state
        self.accounts = accounts
        self.projects = projects
        self.ownVersion = ownVersion
        self.job = job
    }
}

/// One row of the data of vendorAccount.list. `id` is `<provider>:<id>`. `values` has the fields that are not secret.
/// `secret` is `set`, `missing` or `gh`. `state` is `ok`, `failed`, `checking` or `notChecked`. No field holds a token.
public struct VendorAccountRow: Codable, Hashable, Sendable {
    public var id: String
    public var provider: String
    public var displayName: String
    public var layer: String
    public var values: [String: String]
    public var auth: [String]
    public var secret: String
    public var state: String
    public var user: String?
    public var error: String?
    public var projects: [String]
    /// The live feed state of an account that has a feed.
    public var live: String?

    public init(id: String, provider: String, displayName: String, layer: String, values: [String: String], auth: [String],
                secret: String, state: String, user: String? = nil, error: String? = nil, projects: [String], live: String? = nil) {
        self.id = id
        self.provider = provider
        self.displayName = displayName
        self.layer = layer
        self.values = values
        self.auth = auth
        self.secret = secret
        self.state = state
        self.user = user
        self.error = error
        self.projects = projects
        self.live = live
    }
}

/// The args of vendorAccount.add. `token` is a secret.
public struct VendorAccountAddArgs: Codable, Hashable, Sendable {
    public var provider: String
    public var values: [String: String]
    public var token: String?
    public var replace: Bool?
    /// The account that the edit form changes, as <provider>:<id>.
    public var replacing: String?

    public init(provider: String, values: [String: String], token: String? = nil, replace: Bool? = nil, replacing: String? = nil) {
        self.provider = provider
        self.values = values
        self.token = token
        self.replace = replace
        self.replacing = replacing
    }
}

/// The args of vendor.install and vendor.remove.
public struct VendorActionArgs: Codable, Hashable, Sendable {
    public var vendor: String

    public init(vendor: String) { self.vendor = vendor }
}

public enum VendorJob: String, Codable, Hashable, Sendable {
    case installing, removing
}

/// The data of a vendor.install or vendor.remove result.
public struct VendorChange: Codable, Hashable, Sendable {
    public enum Action: String, Codable, Hashable, Sendable {
        case installed, updated, unchanged, removed
    }

    public var vendor: String
    public var binary: String
    public var action: Action
    public var version: String?
    /// The version before an update.
    public var previous: String?
    /// The OverSire copy after the change.
    public var path: String?
    /// trebi-catalog or github-release.
    public var release: String?

    public init(vendor: String, binary: String, action: Action, version: String? = nil, previous: String? = nil,
                path: String? = nil, release: String? = nil) {
        self.vendor = vendor
        self.binary = binary
        self.action = action
        self.version = version
        self.previous = previous
        self.path = path
        self.release = release
    }
}

/// The args of vendor.skill. `vendor` is a provider id: plane, bigtimer or github.
public struct VendorSkillArgs: Codable, Hashable, Sendable {
    public var vendor: String

    public init(vendor: String) { self.vendor = vendor }
}

/// Where the reference part of vendor.skill comes from.
public enum VendorSkillReference: String, Codable, Hashable, Sendable {
    case skill, help, notInstalled
}

/// The data of a vendor.skill result.
public struct VendorSkillOutput: Codable, Hashable, Sendable {
    public var vendor: String
    public var binary: String
    public var path: String?
    public var reference: VendorSkillReference
    public var markdown: String

    public init(vendor: String, binary: String, path: String? = nil, reference: VendorSkillReference, markdown: String) {
        self.vendor = vendor
        self.binary = binary
        self.path = path
        self.reference = reference
        self.markdown = markdown
    }
}

// ─── Vendor data (vendor-data.json) ──────────────────────────────────────────

/// The poll state of one account.
public struct VendorAccountState: Codable, Hashable, Sendable {
    public var account: AccountID
    /// Each feed of the account had a first read.
    public var ready: Bool
    public var polledAt: Date?
    public var blockedUntil: Date?
    public var error: String?
    /// Only an account with a live feed: off, connecting, live, retrying or stopped.
    public var live: String?
}

/// Who reads the vendor data, and if it is complete.
public struct VendorDataState: Codable, Hashable, Sendable {
    public enum Reader: String, Codable, Sendable { case daemon, app, nobody = "none" }

    public var ready: Bool
    public var polling: Bool
    public var reader: Reader
    public var missing: [String]
    public var accounts: [VendorAccountState]
}

/// Names the actor of a change that the app or an agent made.
public struct VendorMark: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case item, epic, run }

    public var kind: Kind
    public var id: String
    /// Only a run.
    public var attempt: Int?
    /// The status option id that the app wrote. The poll then gives no state row.
    public var status: String?
    public var actorType: ActorType
    public var actor: String?
    public var via: String?

    public init(kind: Kind, id: String, attempt: Int? = nil, status: String? = nil, actor: EventActor) {
        self.kind = kind
        self.id = id
        self.attempt = attempt
        self.status = status
        actorType = actor.type
        self.actor = actor.name
        via = actor.via
    }
}

/// A request for a read now.
public struct VendorRefresh: Codable, Hashable, Sendable {
    public var projects: [ProjectRef]?
    public var repos: [String]?
    /// The most seconds that the answer waits for the reads.
    public var wait: Int?
    public var marks: [VendorMark]?
    /// Read soon and answer at once.
    public var hint: Bool?

    public init(projects: [ProjectRef]? = nil, repos: [String]? = nil, wait: Int? = nil, marks: [VendorMark]? = nil, hint: Bool? = nil) {
        self.projects = projects
        self.repos = repos
        self.wait = wait
        self.marks = marks
        self.hint = hint
    }
}

public struct VendorFailure: Codable, Hashable, Sendable {
    /// A repo, or `<account id>/<project id>`.
    public var place: String
    public var error: String

    public init(place: String, error: String) {
        self.place = place
        self.error = error
    }
}

public struct VendorRefreshAnswer: Codable, Hashable, Sendable {
    /// Each read ended.
    public var done: Bool
    public var failed: [VendorFailure]

    public init(done: Bool, failed: [VendorFailure] = []) {
        self.done = done
        self.failed = failed
    }
}
