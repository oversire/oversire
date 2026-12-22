import Foundation
import OverSireCore

// ─── Group joins ─────────────────────────────────────────────────────────────
// The frames that the local daemon sends on its WebSocket during a join, and the text of a failed join.

/// A machine asks to join the group of this daemon. The same shape is an item of GET /v1/group/requests.
public struct JoinRequestFrame: Codable, Hashable, Sendable, Identifiable {
    public var request: String
    public var machine: MachineName
    public var host: String
    public var kind: DeviceKind
    public var confirm: String
    public var expiresAt: Date

    public var id: String { request }

    public init(request: String, machine: MachineName, host: String, kind: DeviceKind = .daemon, confirm: String, expiresAt: Date) {
        self.request = request
        self.machine = machine
        self.host = host
        self.kind = kind
        self.confirm = confirm
        self.expiresAt = expiresAt
    }
}

/// The end of a join request that this daemon sent (POST /v1/group/ask).
public struct JoinResultFrame: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case approved, denied, expired, pending }

    public var host: String
    public var request: String
    public var status: Status
    public var error: String?

    public init(host: String, request: String, status: Status, error: String? = nil) {
        self.host = host
        self.request = request
        self.status = status
        self.error = error
    }
}

/// A typed frame of the local daemon. Other frames (poke, group, store) are not here.
public enum DaemonFrame: Hashable, Sendable {
    case joinRequest(JoinRequestFrame)
    case joinResult(JoinResultFrame)
    /// The home daemon has a new holder of the lease, or the holder released it.
    case lease(Lease)
    /// A runbook run of the daemon changed. Each daemon sends its own runs.
    case runbookRun(RunbookRun)
    /// A conductor run of the home daemon changed (OVERSIRE-1149).
    case conductRun(ConductRun)
    /// A review of the daemon changed. A hint: the app gets the review again.
    case review(ReviewEvent)
    /// A new row of the events table of the daemon.
    case event(Event)
    /// A CLI command for the app. Only the frame of the local daemon counts.
    case appCall(AppCall)
    /// The mirror feed of the home daemon has a new head. A client then pulls.
    case mirror(MirrorFrame)
    /// A click of a client app for the source app. Only the frame of the group home counts.
    case memberCall(MemberCall)
    /// The watch list of the home daemon for the source app.
    case ci(CIFrame)
    /// A link click for this app (link.json). A frame of each linked daemon counts.
    case openRoute(OpenRoute)
    /// A test map changed on the home daemon.
    case testMap(TestMapFrame)
    /// A Verify finding of the home daemon changed.
    case verifyFinding(VerifyFinding)
    /// A Verify run of the daemon changed. The frame type is "verify".
    case verifyRun(VerifyRun)
    /// The Verify placement of the group changed on the home daemon.
    case verifyPlacement(VerifyPlacement)
    /// An artifact of the daemon changed. A hint: the app gets the rows of the key again.
    case artifact(ArtifactFrame)

    /// nil for a frame of another type.
    public static func parse(_ text: String) -> DaemonFrame? {
        struct Head: Decodable { let type: String }
        let data = Data(text.utf8)
        guard let head = try? JSONDecoder().decode(Head.self, from: data) else { return nil }
        switch head.type {
        case "joinRequest": return (try? DaemonClient.decode(data) as JoinRequestFrame).map(DaemonFrame.joinRequest)
        case "joinResult": return (try? DaemonClient.decode(data) as JoinResultFrame).map(DaemonFrame.joinResult)
        case "lease":
            struct Frame: Decodable { let lease: Lease }
            return (try? DaemonClient.decode(data) as Frame).map { .lease($0.lease) }
        case "runbookRun":
            struct Frame: Decodable { let run: RunbookRun }
            return (try? DaemonClient.decode(data) as Frame).map { .runbookRun($0.run) }
        case "conductRun":
            struct Frame: Decodable { let run: ConductRun }
            return (try? DaemonClient.decode(data) as Frame).map { .conductRun($0.run) }
        case "review": return (try? DaemonClient.decode(data) as ReviewEvent).map(DaemonFrame.review)
        case "event": return (try? DaemonClient.decode(data) as Event.Frame).map { .event($0.event) }
        case "appCall":
            struct Frame: Decodable { let call: AppCall }
            return (try? DaemonClient.decode(data) as Frame).map { .appCall($0.call) }
        case "memberCall":
            struct Frame: Decodable { let call: MemberCall }
            return (try? DaemonClient.decode(data) as Frame).map { .memberCall($0.call) }
        case "ci":
            guard let f = try? DaemonClient.decode(data) as CIFrame, f.event == CIFrame.watches else { return nil }
            return .ci(f)
        case "mirror": return (try? DaemonClient.decode(data) as MirrorFrame).map(DaemonFrame.mirror)
        case "testMap": return (try? DaemonClient.decode(data) as TestMapFrame).map(DaemonFrame.testMap)
        case "openRoute": return (try? DaemonClient.decode(data) as OpenRouteFrame).map { .openRoute($0.open) }
        case "verifyFinding": return (try? DaemonClient.decode(data) as VerifyFindingFrame).map { .verifyFinding($0.finding) }
        case "verify": return (try? DaemonClient.decode(data) as VerifyFrame).map { .verifyRun($0.run) }
        case "verifyPlacement": return (try? DaemonClient.decode(data) as VerifyPlacementFrame).map { .verifyPlacement($0.placement) }
        case "artifact": return (try? DaemonClient.decode(data) as ArtifactFrame).map(DaemonFrame.artifact)
        default: return nil
        }
    }
}

extension DaemonClient {
    /// The watches of the group (`GET /v1/ci/watches`). An old daemon answers `notFound`.
    public func ciWatches() async throws -> [CIWatch] { try await get("/v1/ci/watches") }

    /// The open join requests on this daemon.
    public func joinRequests() async throws -> [JoinRequestFrame] { try await get("/v1/group/requests") }

    /// The home daemon waits while the new home copies the stores, so the call has more time than the default.
    @discardableResult
    public func setHome(_ machine: String) async throws -> HomeMove {
        var r = try json("POST", "/v1/group/home", ["machine": machine])
        r.timeoutInterval = 150
        return try Self.decode(try await send(r))
    }

    /// The text of an error of a group route: the "error" field of the body, without the "group: " prefix.
    public static func reason(_ error: Error) -> String {
        guard let e = error as? ProviderError else { return error.localizedDescription }
        switch e {
        case .forbidden: return "The code is not valid or was used."
        case .notFound: return "The daemon does not know this route. Update oversire."
        case .vendor(let code, let text):
            let clean = text.hasPrefix("group: ") ? String(text.dropFirst(7)) : text
            guard !clean.isEmpty else { return "The daemon answered \(code)." }
            let line = clean.prefix(1).uppercased() + clean.dropFirst()
            return ".!?".contains(line.last!) ? line : line + "."
        default: return e.message
        }
    }
}
