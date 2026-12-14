import Cocoa
import OverSireAssistant
import OverSireCore

// The cloud connection of this Mac (OVERSIRE-889): login, logout and live updates on or off, with no UI.
// Settings › Accounts and sync and the cloud actions use one control, so both write the same event rows.
// No row, result or message holds a pairing code or a device token.

enum CloudControlError: Error, Equatable {
    case client(home: String), alreadyIn(String), notIn, noURL, noCredential, busy(String), failed(String)

    var message: String {
        switch self {
        case .client(let home): return "This Mac is a client. Run it on the home Mac \(home)."
        case .alreadyIn(let url): return "This Mac is connected to the cloud at \(url) already. Run oversire cloud logout first."
        case .notIn: return "This Mac is not connected to the cloud. Run oversire cloud login."
        case .noURL: return "Give the URL of the cloud."
        case .noCredential: return "Give the pairing code or the device token."
        case .busy(let title): return "The app is busy: \(title). Try again in a moment."
        case .failed(let message): return message
        }
    }
}

final class CloudControl: @unchecked Sendable {
    struct World: Sendable {
        /// True on a client Mac (ENV.mirrored).
        var isClient: @Sendable () -> Bool
        /// The name of the home Mac, for the refusal of a client.
        var home: @MainActor () -> String
        /// The cloud URL of this Mac. Empty: none.
        var url: @MainActor () -> String
        var device: @MainActor () -> String
        /// True when the Keychain holds a device token.
        var hasToken: @MainActor () -> Bool
        /// True when this Mac is connected. It asks the cloud when the state is not known.
        var joined: @MainActor () async -> Bool
        var enabled: @MainActor () -> Bool
        /// Sets `RELAY.enabled`, saves the config and starts the relay again.
        var setEnabled: @MainActor (Bool) -> Void
        /// Takes the one task slot. Gives nil when it is free, else the title of the running task.
        var begin: @MainActor (String) -> String?
        var end: @MainActor (String, Bool) -> Void
        var busy: @MainActor () -> String?
        /// Pairs, checks the token, keeps it in the Keychain and registers this Mac.
        var connect: @MainActor (String, String) async -> Result<CloudLoginResult, CloudSetupFailure>
        /// After a login: starts the relay again and reads the cloud state.
        var connected: @MainActor () -> Void
        /// Deletes the token and the settings, and starts the relay again.
        var disconnect: @MainActor () -> Void
        var events: @MainActor () -> EventDesk
    }

    private let world: World

    init(world: World) { self.world = world }

    static func live() -> CloudControl {
        func data() -> AppData? { NSApp.delegate as? AppData }
        return CloudControl(world: World(
            isClient: { ENV.mirrored != nil },
            home: { data()?.clientName ?? "home" },
            url: { RELAY.workerURL },
            device: { RELAY.deviceID },
            hasToken: { data()?.cloudSetup.secrets.get(SecretStore.deviceToken) != nil },
            joined: {
                guard let s = data()?.cloudSetup else { return false }
                if s.state.joined { return true }
                guard !RELAY.workerURL.isEmpty, s.secrets.get(SecretStore.deviceToken) != nil else { return false }
                await withCheckedContinuation { c in s.refreshState { c.resume() } }
                return s.state.joined
            },
            enabled: { RELAY.enabled },
            setEnabled: {
                RELAY.enabled = $0
                saveConfig()
                data()?.relay.start()
            },
            begin: { data()?.cloudSetup.begin($0) == false ? (data()?.cloudSetup.busy ?? "a task") : nil },
            end: { data()?.cloudSetup.end($0, ok: $1) },
            busy: { data()?.cloudSetup.busy },
            connect: { u, c in
                guard let s = data()?.cloudSetup else { return .failure(CloudSetupFailure(message: "The app is not ready.")) }
                return await s.connect(url: u, credential: c)
            },
            connected: {
                data()?.relay.start()
                data()?.cloudSetup.refreshState()
            },
            disconnect: {
                data()?.cloudSetup.disconnect()
                data()?.relay.forgetCloudCursor()
                data()?.relay.start()
            },
            events: { EVENTS }))
    }

    /// `cloud:<host>`, or `cloud` when the URL has no host.
    static func name(_ url: String) -> String { URL(string: url)?.host.map { "cloud:\($0)" } ?? "cloud" }

    /// Connects this Mac. `credential` is a pairing code or a device token. It writes one row.
    @MainActor
    func login(url: String?, credential: String, actor: EventActor) async -> Result<CloudLoginResult, CloudControlError> {
        if world.isClient() { return .failure(.client(home: world.home())) }
        let given = url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let target = given.isEmpty ? world.url() : given
        if target.isEmpty { return .failure(.noURL) }
        let secret = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        if secret.isEmpty { return .failure(.noCredential) }
        if await world.joined() { return .failure(.alreadyIn(world.url())) }
        let title = "Connect to \(target)"
        if let running = world.begin(title) { return .failure(.busy(running)) }
        let r = await world.connect(target, secret)
        world.end(title, r.isSuccess)
        switch r {
        case .failure(let f): return .failure(.failed(f.message))
        case .success(let ok):
            world.connected()
            let name = Self.name(ok.url)
            var p: [String: JSONValue] = ["scope": .string("cloud"), "account": .string(name), "provider": .string("cloud"),
                                          "action": .string("loggedIn"), "secret": .bool(true)]
            if !ok.device.isEmpty { p["device"] = .string(ok.device) }
            world.events().action(.accountChanged, item: nil, verb: "account", "Cloud account \(name) logged in",
                                  payload: p, actorType: actor.type, actor: actor.name, via: actor.via)
            return .success(ok)
        }
    }

    /// Deletes the device token and the cloud settings of this Mac. The hooks and the other Macs stay. It writes one row.
    @MainActor
    func logout(actor: EventActor) -> Result<Void, CloudControlError> {
        if world.isClient() { return .failure(.client(home: world.home())) }
        let url = world.url(), device = world.device()
        if !world.hasToken() && url.isEmpty { return .failure(.notIn) }
        if let running = world.busy() { return .failure(.busy(running)) }
        world.disconnect()
        let name = Self.name(url)
        var p: [String: JSONValue] = ["scope": .string("cloud"), "account": .string(name), "provider": .string("cloud")]
        if !device.isEmpty { p["device"] = .string(device) }
        world.events().action(.accountRemoved, item: nil, verb: "account-rm", "Cloud account \(name) logged out",
                              payload: p, actorType: actor.type, actor: actor.name, via: actor.via)
        return .success(())
    }

    /// Turns the live updates on or off. It gives true when the value changed, and then writes one row.
    @MainActor
    func setEnabled(_ on: Bool, actor: EventActor) -> Result<Bool, CloudControlError> {
        if world.isClient() { return .failure(.client(home: world.home())) }
        if on && !world.hasToken() { return .failure(.notIn) }
        guard world.enabled() != on else { return .success(false) }
        world.setEnabled(on)
        let me = world.events().machine()
        world.events().action(.settingsChanged, item: nil, verb: "settings", "Cloud settings changed from \(me)",
                              payload: ["section": .string("cloud"), "keys": .array([.string("enabled")]), "from": .string(me)],
                              actorType: actor.type, actor: actor.name, via: actor.via)
        return .success(true)
    }
}

let CLOUD_CONTROL = CloudControl.live()
