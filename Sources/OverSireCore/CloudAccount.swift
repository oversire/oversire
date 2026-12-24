import Foundation

// ─── OverSire Cloud account and device pairing ──────────────────────────────
// The JSON form is in the $defs of Contract/schema/account.json.

/// A client shows the state. A runner does work orders. A reporter is the home daemon: it only reports waits for cloud alerts.
public enum DeviceRole: String, Codable, Sendable, CaseIterable { case client, runner, reporter }

public struct OverSireAccount: Hashable, Codable, Sendable {
    public let id: String
    public let email: String
    public let createdAt: Date
    public let plan: String
    public let hookRoute: String
    public let stripeCustomer: String?

    public init(id: String, email: String, createdAt: Date, plan: String, hookRoute: String, stripeCustomer: String? = nil) {
        self.id = id
        self.email = email
        self.createdAt = createdAt
        self.plan = plan
        self.hookRoute = hookRoute
        self.stripeCustomer = stripeCustomer
    }
}

/// The answer to POST /pair. The token shows only once.
public struct PairResult: Hashable, Codable, Sendable {
    public let token: String
    public let deviceId: String
    public let role: DeviceRole
    public let account: String
    public let hookRoute: String

    public init(token: String, deviceId: String, role: DeviceRole, account: String, hookRoute: String) {
        self.token = token
        self.deviceId = deviceId
        self.role = role
        self.account = account
        self.hookRoute = hookRoute
    }
}

/// What a login of this Mac to the cloud gives. It holds no token. The role is nil when an old relay has no whoami.
public struct CloudLoginResult: Hashable, Codable, Sendable {
    public let url: String
    public let device: String
    public let role: DeviceRole?

    public init(url: String, device: String, role: DeviceRole? = nil) {
        self.url = url
        self.device = device
        self.role = role
    }
}

/// PUT /v1/cloud/account: the sign-in that the app hands over to the home daemon.
public struct CloudHandover: Hashable, Codable, Sendable {
    public let hub: String
    public let device: String
    public let token: String
    public let on: Bool

    public init(hub: String, device: String, token: String, on: Bool) {
        self.hub = hub
        self.device = device
        self.token = token
        self.on = on
    }
}

/// `signedOut`: a person signed this device out on the home daemon.
public struct CloudHandoverAnswer: Hashable, Codable, Sendable {
    public let taken: Bool
    public let signedOut: Bool

    public init(taken: Bool, signedOut: Bool) {
        self.taken = taken
        self.signedOut = signedOut
    }
}

/// The answer to GET /v1/whoami. An old relay sends only `deviceId`.
public struct WhoAmI: Hashable, Codable, Sendable {
    public let deviceId: String
    public let role: DeviceRole?
    public let account: String?
    public let hookRoute: String?

    public init(deviceId: String, role: DeviceRole? = nil, account: String? = nil, hookRoute: String? = nil) {
        self.deviceId = deviceId
        self.role = role
        self.account = account
        self.hookRoute = hookRoute
    }
}
