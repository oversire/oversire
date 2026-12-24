import Foundation
import OverSireCore

// The sign-in to the cloud is on the home machine (OVERSIRE-1279). The app shows the last `cloud.status` of the home.

/// The answer of `cloud.status`: the fields that the app shows.
struct CloudStatus: Decodable, Equatable {
    struct Hub: Decodable, Equatable {
        struct Device: Decodable, Equatable { let name: String }
        let retentionHours: Int
        let rowsWrittenToday: Int
        let lastWebhookAt: Date?
        let devices: [Device]
    }

    let enabled: Bool
    let state: String
    var error: String?
    var url: String?
    var device: String?
    let signedIn: Bool
    var hub: Hub?
    /// The sentence about the repos and workspaces with no webhook.
    var missingText: String?
}

/// One row of `cloud.hooks`: the webhook of a repo or of a Plane workspace.
struct HookStatus: Decodable, Equatable {
    let target: String
    let vendor: String
    let state: String
    let detail: String
    var hint: String?

    /// The hook is in place.
    var isLive: Bool { state == "live" || state == "waiting" }
    /// A repair can help. A polling-only target needs an admin.
    var fixable: Bool { state == "error" || state == "unknown" }
    var help: String { [detail, hint ?? ""].filter { !$0.isEmpty }.joined(separator: "\n") }
}

extension LiveSync.State {
    init(_ s: CloudStatus) {
        switch s.state {
        case "live": self = .live
        case "connecting": self = .connecting
        case "error": self = .error(s.error ?? "")
        default: self = .off
        }
    }
}

/// With no answer of the home, these values come from this app, which then holds the sign-in, as with an old daemon.
extension LiveSync {
    var cloudEnabled: Bool { daemonCloud?.enabled ?? RELAY.enabled }
    var cloudSignedIn: Bool { daemonCloud?.signedIn ?? !RELAY.deviceID.isEmpty }
    var cloudURL: String { daemonCloud.map { $0.url ?? "" } ?? RELAY.workerURL }
    var cloudDevice: String? { daemonCloud.map(\.device) ?? (RELAY.deviceID.isEmpty ? nil : RELAY.deviceID) }
    var canRun: Bool { cloudEnabled && cloudSignedIn && !cloudURL.isEmpty }

    /// Reads `cloud.status` of a home with the feature actions.
    func refreshCloud(_ actions: AppActionCatalog) {
        read("cloud.status", actions) { [weak self] (status: CloudStatus) in self?.daemonCloud = status }
    }

    /// Reads `cloud.hooks`. The home asks GitHub and Plane, and keeps the answer for 60 s.
    func refreshHooks(_ actions: AppActionCatalog) {
        struct Answer: Decodable { let hooks: [HookStatus] }
        read("cloud.hooks", actions) { [weak self] (answer: Answer) in self?.daemonHooks = answer.hooks }
    }

    /// Does not go through the catalog: an old daemon sends an action that it does not know back
    /// to this app. A client keeps its own values.
    private func read<T: Decodable>(_ action: String, _ actions: AppActionCatalog, into set: @escaping (T) -> Void) {
        guard MODE == .full, group?.actingHome != nil, let forward = actions.forward else { return }
        Task { @MainActor in
            guard let r = try? await forward(MemberCallRequest(action: action)), r.status == .ok, let data = r.data,
                  let answer: T = try? DaemonClient.decode(JSONEncoder().encode(data)) else { return }
            set(answer)
        }
    }
}
