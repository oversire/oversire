import Foundation

/// The id of an epic in its tracker (a Plane module id, a Jira epic id).
public struct EpicID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }
}

public enum EpicState: String, Codable, Sendable, CaseIterable {
    case planned, active, paused, done, canceled

    public var isClosed: Bool { self == .done || self == .canceled }
}

/// The health that an epic update reports.
public enum EpicHealth: String, Sendable, Hashable, Codable, CaseIterable {
    case onTrack = "on_track", atRisk = "at_risk", offTrack = "off_track"

    public var label: String {
        switch self {
        case .onTrack: return "On track"
        case .atRisk: return "At risk"
        case .offTrack: return "Off track"
        }
    }
}

/// The item counts that a vendor gives for an epic. They win over the counts of the snapshot.
public struct EpicCounts: Sendable, Hashable, Codable {
    public var total: Int
    public var done: Int
    public var inProgress: Int
    public var blocked: Int
    public var estimateMinutes: Int?

    public init(total: Int, done: Int, inProgress: Int = 0, blocked: Int = 0, estimateMinutes: Int? = nil) {
        self.total = total
        self.done = done
        self.inProgress = inProgress
        self.blocked = blocked
        self.estimateMinutes = estimateMinutes
    }
}

/// A field that an epic of a vendor can have. Open set, like `Capability`.
public struct EpicField: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    public static let goal: EpicField = "goal"
    public static let startDate: EpicField = "startDate"
    public static let targetDate: EpicField = "targetDate"
    public static let lead: EpicField = "lead"
    /// An epic can hold items of other projects.
    public static let crossProject: EpicField = "crossProject"
}

public struct Epic: Codable, Hashable, Sendable, Identifiable {
    public let id: EpicID
    public var key: String?            // vendor key (Jira PROJ-5); nil for a Plane module
    public var title: String
    public var goal: String?           // Markdown
    public var state: EpicState
    public var nativeState: String     // "in-progress", "cancelled", ...
    public var lead: String?           // person id, same ids as Item.assignees
    public var startDate: Date?
    public var targetDate: Date?
    public let url: String
    public let project: ProjectRef
    public var createdAt: Date?
    public var updatedAt: Date?
    /// Item id → the date the item joined. Nil when the vendor does not tell.
    public var linkedAt: [String: Date]?
    /// The health of the newest update. Nil when the vendor has no health or the epic has no target date.
    public var health: EpicHealth? = nil
    /// The item counts of the vendor. Nil when the vendor gives none.
    public var counts: EpicCounts? = nil

    public init(id: EpicID, key: String? = nil, title: String, goal: String? = nil, state: EpicState, nativeState: String = "",
                lead: String? = nil, startDate: Date? = nil, targetDate: Date? = nil, url: String, project: ProjectRef,
                createdAt: Date? = nil, updatedAt: Date? = nil, linkedAt: [String: Date]? = nil, health: EpicHealth? = nil,
                counts: EpicCounts? = nil) {
        self.id = id
        self.key = key
        self.title = title
        self.goal = goal
        self.state = state
        self.nativeState = nativeState
        self.lead = lead
        self.startDate = startDate
        self.targetDate = targetDate
        self.url = url
        self.project = project
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.linkedAt = linkedAt
        self.health = health
        self.counts = counts
    }

    /// The `item` of the event rows of the epic. It matches the Key pattern and has at most 60 characters.
    public var eventKey: String {
        if let key, !key.isEmpty { return key.uppercased() }
        return "EPIC-" + String(SHA256Digest.hex(of: project.storeKey + id.rawValue).prefix(12)).uppercased()
    }
}

public struct EpicDraft: Sendable, Hashable {
    public var title: String
    public var goal: String?
    public var state: EpicState
    public var lead: String?
    public var startDate: Date?
    public var targetDate: Date?

    public init(title: String, goal: String? = nil, state: EpicState = .planned, lead: String? = nil, startDate: Date? = nil,
                targetDate: Date? = nil) {
        self.title = title
        self.goal = goal
        self.state = state
        self.lead = lead
        self.startDate = startDate
        self.targetDate = targetDate
    }
}

/// A write to an epic. Nil fields stay as they are. `clear` removes a value, so no field needs a double optional.
public struct EpicPatch: Sendable, Hashable {
    public var title: String?
    public var goal: String?
    public var state: EpicState?
    public var lead: String?
    public var startDate: Date?
    public var targetDate: Date?
    public var clear: Set<EpicField>

    public init(title: String? = nil, goal: String? = nil, state: EpicState? = nil, lead: String? = nil, startDate: Date? = nil,
                targetDate: Date? = nil, clear: Set<EpicField> = []) {
        self.title = title
        self.goal = goal
        self.state = state
        self.lead = lead
        self.startDate = startDate
        self.targetDate = targetDate
        self.clear = clear
    }

    public var isEmpty: Bool { self == EpicPatch() }
}

/// The progress of an epic. Derived from the snapshot, never stored.
public struct EpicRollup: Hashable, Sendable {
    public let epic: Epic
    public let total: Int, done: Int, started: Int, open: Int
    /// Nil if the epic is not late. Late: the target date is before today, the epic is not closed and an item is open.
    public let lateDays: Int?
    /// The epic is open and all its items are closed.
    public let readyToClose: Bool
    /// Item ids in the order of `ProjectSnapshot.nextReady`.
    public let next: [String]
}

/// Scope and done over time, from the event rows of an epic.
public struct EpicBurnUp: Hashable, Sendable {
    public struct Point: Hashable, Sendable {
        public let at: Date
        public let scope: Int
        public let done: Int
    }

    public let points: [Point]
    public let target: Date?
    /// The x range of the chart. `end` is `now` for an open epic and the last event for a closed one.
    public let start: Date
    public let end: Date
    public let closed: Bool

    public init(points: [Point], target: Date?, start: Date, end: Date, closed: Bool) {
        self.points = points
        self.target = target
        self.start = start
        self.end = end
        self.closed = closed
    }

    /// `rows`: the `epic.*` rows of the epic and the `item.state_changed` rows of its items. Rows apply in buckets of
    /// one minute, with at most one point for each bucket. Done counts only the members, so it never passes the scope.
    /// The last point is `current`, at `end`.
    public static func build(epicKey: String, rows: [Event], now: Date, current: EpicRollup) -> EpicBurnUp {
        let epic = current.epic
        var members: Set<String> = []
        var closed: Set<String> = []
        var points: [Point] = []
        let sorted = rows.sorted(by: { ($0.at, $0.seq) < ($1.at, $1.seq) })
        func bucket(_ e: Event) -> Int { Int(floor(e.at.timeIntervalSince1970 / 60)) }
        var i = 0
        while i < sorted.count {
            let b = bucket(sorted[i])
            var last = sorted[i].at
            while i < sorted.count, bucket(sorted[i]) == b {
                let e = sorted[i]
                i += 1
                guard let item = e.item?.uppercased() else { continue }
                switch e.kind {
                case .epicItemAdded where e.parentItem?.uppercased() == epicKey.uppercased():
                    members.insert(item)
                case .epicItemRemoved where e.parentItem?.uppercased() == epicKey.uppercased():
                    members.remove(item)
                case .itemStateChanged:
                    guard case .string(let group)? = e.payload?["group"] else { continue }
                    if group == "completed" || group == "cancelled" || group == "canceled" { closed.insert(item) } else { closed.remove(item) }
                default: continue
                }
                last = e.at
            }
            let (scope, done) = (members.count, members.intersection(closed).count)
            if let p = points.last, (p.scope, p.done) == (scope, done) { continue }
            if points.isEmpty, scope == 0, done == 0 { continue }
            points.append(Point(at: last, scope: scope, done: done))
        }
        let isClosed = epic.state.isClosed
        let end = isClosed ? (sorted.last?.at ?? epic.updatedAt ?? now) : now
        let known = ([sorted.first?.at, epic.createdAt, epic.startDate].compactMap { $0 })
        let start = min(known.min() ?? end, end.addingTimeInterval(-3600))
        let final = Point(at: end, scope: current.total, done: min(current.done, current.total))
        if points.last?.at == end { points.removeLast() }
        points.append(final)
        return EpicBurnUp(points: points, target: epic.targetDate, start: start, end: end, closed: isClosed)
    }
}

/// Where the epic of an item comes from. `fromItemId` and `fromKey` name the ancestor, and are nil for an own epic.
public struct EpicSource: Hashable, Sendable {
    public let epicId: EpicID
    public let fromItemId: String?
    public let fromKey: String?

    public init(epicId: EpicID, fromItemId: String? = nil, fromKey: String? = nil) {
        self.epicId = epicId
        self.fromItemId = fromItemId
        self.fromKey = fromKey
    }
}

/// A tracker that groups items in epics: a Plane module, a Jira epic.
public protocol EpicTracking: Tracker {
    /// All epics of the project, in all states.
    func epics(in p: ProjectRef) async throws -> [Epic]
    func createEpic(_ d: EpicDraft, in p: ProjectRef) async throws -> Epic
    func updateEpic(_ e: Epic, _ patch: EpicPatch) async throws -> Epic
    /// A nil epic removes the item from all epics. `ProviderError.unsupported(.epics)` when the epic is in another project
    /// and the vendor has no cross-project epics.
    func setEpic(_ epic: EpicID?, for item: ItemRef) async throws
}

/// A tracker with epic updates: a note with an optional health. An update only adds to the epic, so it is not in `EpicPatch`.
/// Errors: `ProviderError.unsupported(.epicHealth)`, `.vendor(code:message:)` for a refused value, `.notFound`.
public protocol EpicUpdating: EpicTracking {
    func postUpdate(_ e: Epic, health: EpicHealth?, markdown: String) async throws
}

extension ProjectSnapshot {
    public func epic(_ id: EpicID) -> Epic? { epics?.first { $0.id == id } }

    /// The epic of an item. The loaded item wins over the index.
    public func epicId(of itemId: String) -> EpicID? {
        if let i = items.first(where: { $0.id == itemId }) { return i.epicId }
        return index?.first { $0.id == itemId }?.epicId
    }

    /// The parent of an item. The loaded item wins over the index.
    public func parentId(of itemId: String) -> String? {
        if let i = items.first(where: { $0.id == itemId }) { return i.parentId }
        return index?.first { $0.id == itemId }?.parentId
    }

    /// The key of an item. The loaded item wins over the index.
    public func key(of itemId: String) -> String? {
        if let i = items.first(where: { $0.id == itemId }) { return i.key }
        return index?.first { $0.id == itemId }?.key
    }

    /// The own epic of the item, else the epic of the nearest ancestor with one. An epic that `epics` does not list
    /// counts as no epic. The walk stops at a loop and after 32 steps.
    public func epicSource(of itemId: String) -> EpicSource? {
        var id = itemId
        var seen: Set<String> = []
        for step in 0..<32 {
            guard seen.insert(id).inserted else { return nil }
            if let e = epicId(of: id), epic(e) != nil {
                return step == 0 ? EpicSource(epicId: e) : EpicSource(epicId: e, fromItemId: id, fromKey: key(of: id))
            }
            guard let parent = parentId(of: id) else { return nil }
            id = parent
        }
        return nil
    }

    /// The loaded sub-items in key number order: ENG-9 before ENG-10.
    public func subItemsByKey(of parentId: String) -> [Item] {
        func n(_ k: String) -> Int { Int(k.split(separator: "-").last ?? "") ?? 0 }
        return items.filter { $0.parentId == parentId }.sorted { (n($0.key), $0.key) < (n($1.key), $1.key) }
    }

    /// The loaded and the index-only items of the epic, one row for each id.
    public func members(of id: EpicID) -> [(id: String, key: String?, state: String?)] {
        var out: [(id: String, key: String?, state: String?)] = []
        var seen = Set<String>()
        for i in items where seen.insert(i.id).inserted && i.epicId == id { out.append((i.id, i.key, i.statusOptionId)) }
        for s in index ?? [] where seen.insert(s.id).inserted && s.epicId == id { out.append((s.id, s.key, s.stateId)) }
        return out
    }

    public func rollup(_ epic: Epic, blocked: Set<String> = [], now: Date = Date()) -> EpicRollup {
        let m = members(of: epic.id)
        var (total, done) = (m.count, m.filter { isClosed($0.state) }.count)
        var started = m.filter { [.progress, .review].contains(option($0.state)?.category) }.count
        if let c = epic.counts { (total, done, started) = (c.total, c.done, c.inProgress + c.blocked) }
        let open = total - done
        var late: Int?
        if let target = epic.targetDate, !epic.state.isClosed, open > 0 {
            let cal = Calendar.current
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: target), to: cal.startOfDay(for: now)).day ?? 0
            late = days > 0 ? days : nil
        }
        return EpicRollup(epic: epic, total: total, done: done, started: started, open: open, lateDays: late,
                          readyToClose: !epic.state.isClosed && total > 0 && open == 0,
                          next: nextReady(in: epic.id, blocked: blocked).map(\.id))
    }

    /// Loaded items of the epic that can start: open, not in progress or review, not blocked. Priority first, then `sorted`.
    public func nextReady(in id: EpicID, blocked: Set<String> = []) -> [Item] {
        let ready = items.filter {
            guard $0.epicId == id, !blocked.contains($0.id) else { return false }
            return ![.progress, .review, .done].contains(option($0.statusOptionId)?.category)
        }
        let order = Dictionary(uniqueKeysWithValues: sorted(ready).enumerated().map { ($1.id, $0) })
        return ready.sorted { a, b in
            let (ra, rb) = (LaneOrder.rank(a.fields["Priority"]), LaneOrder.rank(b.fields["Priority"]))
            return ra != rb ? ra < rb : order[a.id]! < order[b.id]!
        }
    }

    /// Open epics first (target date, then title), then closed epics with items, then the items with no epic.
    public func epicGroups(_ list: [Item]) -> [(epic: Epic?, items: [Item])] {
        let known = Set((epics ?? []).map(\.id))
        let by = Dictionary(grouping: list.filter { $0.epicId.map(known.contains) ?? false }, by: { $0.epicId! })
        func order(_ a: Epic, _ b: Epic) -> Bool {
            switch (a.targetDate, b.targetDate) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
        }
        let all = epics ?? []
        var out: [(epic: Epic?, items: [Item])] = all.filter { !$0.state.isClosed }.sorted(by: order).map { ($0, by[$0.id] ?? []) }
        out += all.filter { $0.state.isClosed && by[$0.id] != nil }.sorted(by: order).map { ($0, by[$0.id] ?? []) }
        let none = list.filter { $0.epicId.map { !known.contains($0) } ?? true }
        if !none.isEmpty { out.append((nil, none)) }
        return out
    }
}

/// SHA-256 in plain Swift, so that Core stays Foundation only.
private enum SHA256Digest {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    static func hex(of text: String) -> String {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var msg = Array(text.utf8)
        let bits = UInt64(msg.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        msg += (0..<8).map { UInt8(truncatingIfNeeded: bits >> UInt64(56 - 8 * $0)) }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        for block in stride(from: 0, to: msg.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                w[i] = (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(msg[block + 4 * i + $1]) }
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var v = h
            for i in 0..<64 {
                let s1 = rotr(v[4], 6) ^ rotr(v[4], 11) ^ rotr(v[4], 25)
                let ch = (v[4] & v[5]) ^ (~v[4] & v[6])
                let t1 = v[7] &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(v[0], 2) ^ rotr(v[0], 13) ^ rotr(v[0], 22)
                let maj = (v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2])
                let t2 = s0 &+ maj
                v = [t1 &+ t2, v[0], v[1], v[2], v[3] &+ t1, v[4], v[5], v[6]]
            }
            for i in 0..<8 { h[i] = h[i] &+ v[i] }
        }
        return h.map { String(format: "%08x", $0) }.joined()
    }
}

/// The short IDs of a set of epics: the vendor key, else the tail of the native id.
public struct EpicShortIDs: Sendable, Hashable {
    public static let tailLength = 6
    public static let minQuery = 4

    private var ids: [String: String] = [:]

    public init(_ epics: [Epic]) {
        var tails: [(slot: String, hex: String)] = []
        for e in epics {
            let slot = Self.slot(e)
            if let k = e.key, !k.isEmpty { ids[slot] = k; continue }
            if let h = Self.hex(e.id), h.count > Self.tailLength { tails.append((slot, h)) } else { ids[slot] = e.id.rawValue.lowercased() }
        }
        // Grow the tail until no other epic shares it (like git short SHAs).
        var n = Self.tailLength
        var open = tails
        while !open.isEmpty {
            var counts: [String: Int] = [:]
            for t in open { counts[String(t.hex.suffix(n)), default: 0] += 1 }
            var next: [(slot: String, hex: String)] = []
            for t in open {
                let tail = String(t.hex.suffix(n))
                if counts[tail] == 1 || n >= t.hex.count { ids[t.slot] = tail } else { next.append(t) }
            }
            open = next
            n += 1
        }
    }

    public subscript(_ e: Epic) -> String { ids[Self.slot(e)] ?? e.id.rawValue.lowercased() }

    /// The id in lower case with no dashes. Nil when a character is not hex.
    public static func hex(_ id: EpicID) -> String? {
        let h = id.rawValue.lowercased().replacingOccurrences(of: "-", with: "")
        guard !h.isEmpty, h.allSatisfy({ $0.isHexDigit }) else { return nil }
        return h
    }

    private static func slot(_ e: Epic) -> String { e.project.storeKey + "|" + e.id.rawValue }
}

public enum EpicMatch: Equatable, Sendable {
    case one(Epic), many([Epic]), none
}

extension EpicShortIDs {
    /// Finds epics by full id, key, hex tail (4 or more characters) or title. The first step with a match wins.
    public func find(_ text: String, in epics: [Epic]) -> EpicMatch {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return .none }
        let lower = q.lowercased()
        var steps: [[Epic]] = [
            epics.filter { $0.id.rawValue.lowercased() == lower },
            epics.filter { ($0.key ?? "").lowercased() == lower },
        ]
        let tail = lower.replacingOccurrences(of: "-", with: "")
        if tail.count >= Self.minQuery, tail.allSatisfy({ $0.isHexDigit }) {
            steps.append(epics.filter { Self.hex($0.id)?.hasSuffix(tail) == true })
        }
        steps.append(epics.filter { $0.title.caseInsensitiveCompare(q) == .orderedSame })
        for hits in steps where !hits.isEmpty { return hits.count == 1 ? .one(hits[0]) : .many(hits) }
        return .none
    }
}
