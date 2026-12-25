import Foundation

// The Insights stats of the home daemon. Contract: ci-stats.json and verify-stats.json.

public struct CITotals: Codable, Hashable, Sendable {
    public var runs: Int
    public var minutes: Double
    public var passRate: Double
    public var medianMinutes: Double
    public var p90Minutes: Double
    public var reruns: Int
    public var hung: Int
    public var hungMinutes: Double?
    public var failedRate: Double

    public init(runs: Int = 0, minutes: Double = 0, passRate: Double = 0, medianMinutes: Double = 0, p90Minutes: Double = 0,
                reruns: Int = 0, hung: Int = 0, hungMinutes: Double? = nil, failedRate: Double = 0) {
        self.runs = runs
        self.minutes = minutes
        self.passRate = passRate
        self.medianMinutes = medianMinutes
        self.p90Minutes = p90Minutes
        self.reruns = reruns
        self.hung = hung
        self.hungMinutes = hungMinutes
        self.failedRate = failedRate
    }
}

public struct CIRepoStats: Codable, Hashable, Sendable {
    public var repo: String
    public var org: String
    public var runs: Int
    public var minutes: Double
    public var previousMinutes: Double
    public var passRate: Double
    public var medianMinutes: Double
    public var p90Minutes: Double
    /// Open findings of the repo.
    public var findings: Int

    public init(repo: String, org: String, runs: Int, minutes: Double, previousMinutes: Double, passRate: Double,
                medianMinutes: Double, p90Minutes: Double, findings: Int) {
        self.repo = repo
        self.org = org
        self.runs = runs
        self.minutes = minutes
        self.previousMinutes = previousMinutes
        self.passRate = passRate
        self.medianMinutes = medianMinutes
        self.p90Minutes = p90Minutes
        self.findings = findings
    }
}

public struct CIStats: Codable, Hashable, Sendable {
    public struct Day: Codable, Hashable, Sendable {
        /// A UTC day, YYYY-MM-DD.
        public var day: String
        public var minutes: Double
        public var previousMinutes: Double

        public init(day: String, minutes: Double, previousMinutes: Double) {
            self.day = day
            self.minutes = minutes
            self.previousMinutes = previousMinutes
        }
    }

    public struct Trigger: Codable, Hashable, Sendable {
        public var event: String
        public var minutes: Double
        public var runs: Int

        public init(event: String, minutes: Double, runs: Int) {
            self.event = event
            self.minutes = minutes
            self.runs = runs
        }
    }

    public struct Week: Codable, Hashable, Sendable {
        public var weekStart: String
        public var runs: Int
        public var minutes: Double

        public init(weekStart: String, runs: Int, minutes: Double) {
            self.weekStart = weekStart
            self.runs = runs
            self.minutes = minutes
        }
    }

    public struct Workflow: Codable, Hashable, Sendable {
        public var repo: String
        public var workflow: String
        public var path: String?
        /// The events, most minutes first, with ", " between them.
        public var trigger: String
        public var runs: Int
        public var minutes: Double
        public var avgMinutes: Double
        public var failed: Int

        public init(repo: String, workflow: String, path: String? = nil, trigger: String, runs: Int, minutes: Double,
                    avgMinutes: Double, failed: Int) {
            self.repo = repo
            self.workflow = workflow
            self.path = path
            self.trigger = trigger
            self.runs = runs
            self.minutes = minutes
            self.avgMinutes = avgMinutes
            self.failed = failed
        }
    }

    public struct LongRun: Codable, Hashable, Sendable {
        public var repo: String
        public var workflow: String
        public var run: String
        public var number: Int
        public var url: String
        public var minutes: Double
        public var conclusion: String
        public var event: String?
        public var at: Date?

        public init(repo: String, workflow: String, run: String, number: Int, url: String, minutes: Double, conclusion: String,
                    event: String? = nil, at: Date? = nil) {
            self.repo = repo
            self.workflow = workflow
            self.run = run
            self.number = number
            self.url = url
            self.minutes = minutes
            self.conclusion = conclusion
            self.event = event
            self.at = at
        }
    }

    public struct FailThenPass: Codable, Hashable, Sendable {
        public var repo: String
        public var workflow: String
        public var event: String?
        public var sha: String
        public var failedRun: String
        public var passedRun: String
        public var minutes: Double

        public init(repo: String, workflow: String, event: String? = nil, sha: String, failedRun: String, passedRun: String, minutes: Double) {
            self.repo = repo
            self.workflow = workflow
            self.event = event
            self.sha = sha
            self.failedRun = failedRun
            self.passedRun = passedRun
            self.minutes = minutes
        }
    }

    public struct RunnerWait: Codable, Hashable, Sendable {
        public var medianSeconds: Double
        public var p90Seconds: Double
        public var topRepo: String?
        public var topRepoSeconds: Double?

        public init(medianSeconds: Double = 0, p90Seconds: Double = 0, topRepo: String? = nil, topRepoSeconds: Double? = nil) {
            self.medianSeconds = medianSeconds
            self.p90Seconds = p90Seconds
            self.topRepo = topRepo
            self.topRepoSeconds = topRepoSeconds
        }
    }

    public struct RerunTop: Codable, Hashable, Sendable {
        public var repo: String
        public var reruns: Int

        public init(repo: String, reruns: Int) {
            self.repo = repo
            self.reruns = reruns
        }
    }

    public var days: Int
    public var org: String?
    public var since: Date
    public var until: Date
    /// The days of the period before that the Book holds.
    public var previousDays: Int?
    public var current: CITotals
    public var previous: CITotals
    public var daily: [Day]
    public var byTrigger: [Trigger]
    public var weekly: [Week]
    public var repos: [CIRepoStats]
    public var workflows: [Workflow]
    public var longest: [LongRun]
    public var failThenPass: [FailThenPass]
    public var runnerWait: RunnerWait
    public var rerunTop: RerunTop?
    public var releaseShare: Double
    /// The Markdown report, only when the caller asks for it.
    public var report: String?

    public init(days: Int, org: String? = nil, since: Date, until: Date, previousDays: Int? = nil, current: CITotals, previous: CITotals,
                daily: [Day] = [], byTrigger: [Trigger] = [], weekly: [Week] = [], repos: [CIRepoStats] = [], workflows: [Workflow] = [],
                longest: [LongRun] = [], failThenPass: [FailThenPass] = [], runnerWait: RunnerWait = RunnerWait(),
                rerunTop: RerunTop? = nil, releaseShare: Double = 0) {
        self.days = days
        self.org = org
        self.since = since
        self.until = until
        self.previousDays = previousDays
        self.current = current
        self.previous = previous
        self.daily = daily
        self.byTrigger = byTrigger
        self.weekly = weekly
        self.repos = repos
        self.workflows = workflows
        self.longest = longest
        self.failThenPass = failThenPass
        self.runnerWait = runnerWait
        self.rerunTop = rerunTop
        self.releaseShare = releaseShare
    }
}

/// The request counts of one period.
public struct VerifyCounts: Codable, Hashable, Sendable {
    public var requests: Int
    public var ran: Int
    public var cached: Int
    public var shared: Int
    public var ciJobsCovered: Int?
    public var savedSeconds: Double

    public init(requests: Int = 0, ran: Int = 0, cached: Int = 0, shared: Int = 0, ciJobsCovered: Int? = nil, savedSeconds: Double = 0) {
        self.requests = requests
        self.ran = ran
        self.cached = cached
        self.shared = shared
        self.ciJobsCovered = ciJobsCovered
        self.savedSeconds = savedSeconds
    }
}

public struct VerifyStats: Codable, Hashable, Sendable {
    public struct Slots: Codable, Hashable, Sendable {
        public var machine: String
        public var used: Double
        public var total: Int

        public init(machine: String, used: Double, total: Int) {
            self.machine = machine
            self.used = used
            self.total = total
        }
    }

    public enum Pressure: String, Codable, Hashable, Sendable { case normal, warn, critical }

    public struct Waits: Codable, Hashable, Sendable {
        public var medianSeconds: Double
        public var p90Seconds: Double
        public var over5min: Int
        public var peakQueue: Int
        public var peakAt: Date?
        public var memoryPressure: Pressure?

        public init(medianSeconds: Double = 0, p90Seconds: Double = 0, over5min: Int = 0, peakQueue: Int = 0, peakAt: Date? = nil,
                    memoryPressure: Pressure? = nil) {
            self.medianSeconds = medianSeconds
            self.p90Seconds = p90Seconds
            self.over5min = over5min
            self.peakQueue = peakQueue
            self.peakAt = peakAt
            self.memoryPressure = memoryPressure
        }
    }

    /// The use of Verify by the agents, from the turn.ended rows. local includes escapes.
    public struct Bypass: Codable, Hashable, Sendable {
        /// The counts of one agent (harness/model) or one repo. An empty name: no repo.
        public struct Row: Codable, Hashable, Sendable {
            public var name: String
            public var turns: Int
            public var unseenTurns: Int
            public var verified: Int
            public var local: Int
            public var escapes: Int
            public var refused: Int
            /// Git commands that skip the git hooks. Absent from an old daemon.
            public var hookBypasses: Int?

            public init(name: String, turns: Int, unseenTurns: Int, verified: Int, local: Int, escapes: Int, refused: Int, hookBypasses: Int? = nil) {
                self.name = name
                self.turns = turns
                self.unseenTurns = unseenTurns
                self.verified = verified
                self.local = local
                self.escapes = escapes
                self.refused = refused
                self.hookBypasses = hookBypasses
            }
        }

        /// Turns with hook counts.
        public var turns: Int
        /// Turns of Orca sessions that the hooks did not see.
        public var unseenTurns: Int
        public var verified: Int
        public var local: Int
        public var escapes: Int
        public var refused: Int
        /// Git commands that skip the git hooks. Absent from an old daemon.
        public var hookBypasses: Int?
        public var agents: [Row]
        public var repos: [Row]

        public init(turns: Int, unseenTurns: Int, verified: Int, local: Int, escapes: Int, refused: Int, hookBypasses: Int? = nil, agents: [Row] = [], repos: [Row] = []) {
            self.turns = turns
            self.unseenTurns = unseenTurns
            self.verified = verified
            self.local = local
            self.escapes = escapes
            self.refused = refused
            self.hookBypasses = hookBypasses
            self.agents = agents
            self.repos = repos
        }
    }

    public struct Repo: Codable, Hashable, Sendable {
        public var repo: String
        public var requests: Int
        public var cachedRate: Double
        public var medianSeconds: Double
        public var selected: Int?
        public var targets: Int?
        public var mapKind: String?
        public var mapState: String?

        public init(repo: String, requests: Int, cachedRate: Double, medianSeconds: Double, selected: Int? = nil, targets: Int? = nil,
                    mapKind: String? = nil, mapState: String? = nil) {
            self.repo = repo
            self.requests = requests
            self.cachedRate = cachedRate
            self.medianSeconds = medianSeconds
            self.selected = selected
            self.targets = targets
            self.mapKind = mapKind
            self.mapState = mapState
        }
    }

    public var days: Int
    public var org: String?
    public var since: Date
    public var until: Date
    public var requests: Int
    public var ran: Int
    public var cached: Int
    public var shared: Int
    public var ciJobsCovered: Int?
    public var savedSeconds: Double
    public var previous: VerifyCounts
    public var slots: [Slots]
    /// Requests for each hour of the day. All organizations.
    public var byHour: [Int]
    public var waits: Waits
    public var repos: [Repo]
    /// Nil: an old daemon.
    public var bypass: Bypass?

    public init(days: Int, org: String? = nil, since: Date, until: Date, counts: VerifyCounts, previous: VerifyCounts = VerifyCounts(),
                slots: [Slots] = [], byHour: [Int] = Array(repeating: 0, count: 24), waits: Waits = Waits(), repos: [Repo] = [],
                bypass: Bypass? = nil) {
        self.days = days
        self.org = org
        self.since = since
        self.until = until
        self.requests = counts.requests
        self.ran = counts.ran
        self.cached = counts.cached
        self.shared = counts.shared
        self.ciJobsCovered = counts.ciJobsCovered
        self.savedSeconds = counts.savedSeconds
        self.previous = previous
        self.slots = slots
        self.byHour = byHour
        self.waits = waits
        self.repos = repos
        self.bypass = bypass
    }

    public var counts: VerifyCounts {
        VerifyCounts(requests: requests, ran: ran, cached: cached, shared: shared, ciJobsCovered: ciJobsCovered, savedSeconds: savedSeconds)
    }
}
