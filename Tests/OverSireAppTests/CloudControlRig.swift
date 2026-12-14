import OverSireCore
import OverSireSync
import XCTest
@testable import OverSireApp

/// A fake world for CloudControl. No Keychain, no network, no relay.
@MainActor
final class CloudControlRig {
    /// The state that the fake world reads and writes.
    final class State: @unchecked Sendable {
        var client = false
        var url = ""
        var device = ""
        var token = false
        var enabled = false
        var running: String?
        var connect: Result<CloudLoginResult, CloudSetupFailure> = .success(CloudLoginResult(url: "https://c.example.com", device: "d1", role: .client))
        var connects: [(url: String, credential: String)] = []
        var connected = 0
        var disconnects = 0
        var starts = 0
        var ends: [(title: String, ok: Bool)] = []
    }

    let outlet = AccountDeskRig.Outlet()
    let state = State()
    let events: EventDesk
    let control: CloudControl

    init() {
        let events = EventDesk(outlet: outlet)
        events.machine = { "mbp" }
        events.email = { "me@example.com" }
        self.events = events
        let state = state
        control = CloudControl(world: .init(
            isClient: { state.client },
            home: { "mini" },
            url: { state.url },
            device: { state.device },
            hasToken: { state.token },
            joined: { state.token && !state.url.isEmpty },
            enabled: { state.enabled },
            setEnabled: { state.enabled = $0; state.starts += 1 },
            begin: { _ in state.running },
            end: { state.ends.append(($0, $1)) },
            busy: { state.running },
            connect: { u, c in
                state.connects.append((u, c))
                if case .success(let ok) = state.connect { state.url = ok.url; state.device = ok.device; state.token = true; state.enabled = true }
                return state.connect
            },
            connected: { state.connected += 1 },
            disconnect: { state.disconnects += 1; state.url = ""; state.device = ""; state.token = false; state.enabled = false },
            events: { events }))
    }

    /// The rows after the sends end.
    func rows() async -> [EventDraft] {
        await events.settled()
        return await outlet.rows
    }
}
